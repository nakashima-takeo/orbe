import CoreGraphics
import Foundation

extension HarnessStreamEntryMapper {
  /// 確定履歴上のターンの終了状態。
  enum CommittedTurnTerminalState: Equatable {
    case none
    case completed
    case failed
    case cancelled
  }

  /// 確定履歴の 1 パス走査で集めるターン単位の確定メタ（無害化・有界化済み）。
  struct CommittedTurnRecord: Equatable {
    let turnIndex: Int
    let anchorId: String
    let promptExcerpt: String
    /// 直前に親ハンドオフ境界があるか（連続ハンドオフで元の CLI へ戻った場合も境界とする）。
    let precededByHandoff: Bool
    var inferredKind: HarnessAgentKind?
    var inferredModel: String?
    var completionMeta: HarnessTurnMeta?
    var terminalState: CommittedTurnTerminalState
  }

  /// `mapCommitted` の走査に相乗りして、ターン起点・親ハンドオフ境界・CLI／モデルの前方伝播・
  /// 完了メタ・終了状態をターンごとに集める。
  struct TurnRecordCollector {
    private(set) var records: [CommittedTurnRecord] = []
    private var runningKind: HarnessAgentKind?
    private var runningModel: String?
    private var hasPendingHandoff = false

    init(initialKind: HarnessAgentKind?) {
      runningKind = initialKind
    }

    mutating func observe(pieces: [MappedPiece]) {
      for piece in pieces where piece.isTurnAnchor {
        guard case .userTurn(let skill, let text) = piece.kind else { continue }
        let raw = skill.map { text.isEmpty ? $0 : "\($0) \(text)" } ?? text
        let turnIndex = records.count
        records.append(
          CommittedTurnRecord(
            turnIndex: turnIndex,
            anchorId: piece.id,
            promptExcerpt: HarnessTextSanitizer.sanitizeTitle(raw, limit: 200),
            precededByHandoff: turnIndex > 0 && hasPendingHandoff,
            inferredKind: runningKind,
            inferredModel: runningModel,
            completionMeta: nil,
            terminalState: .none))
        hasPendingHandoff = false
      }
    }

    mutating func observe(entry: HarnessEntry) {
      switch entry {
      case .connected(let info):
        if let model = HarnessTextSanitizer.sanitizeOptionalTitle(info.model) {
          runningModel = model
        } else if !info.resumed {
          runningModel = nil
        }
      case .model(let modelEntry)
      where modelEntry.result == .switched || modelEntry.result == .fallback:
        runningModel = HarnessTextSanitizer.sanitizeOptionalTitle(modelEntry.current)
      case .parentHandoff(let handoff):
        hasPendingHandoff = true
        runningKind = handoff.toKind
        runningModel = HarnessTextSanitizer.sanitizeOptionalTitle(handoff.toModel)
      case .outcome(.completed(let waits, _, _, let meta)) where waits.isEmpty:
        completeLastTurn(meta: meta)
      case .outcome(.failed):
        setLastTerminalState(.failed)
      case .outcome(.cancelled), .cancelled:
        setLastTerminalState(.cancelled)
      default:
        break
      }
    }

    private mutating func completeLastTurn(meta: HarnessTurnMeta?) {
      guard !records.isEmpty else { return }
      let last = records.count - 1
      records[last].terminalState = .completed
      guard let meta else { return }
      let safeModel = HarnessTextSanitizer.sanitizeOptionalTitle(meta.model)
      records[last].completionMeta = HarnessTurnMeta(
        kind: meta.kind, model: safeModel, durationMs: meta.durationMs)
      if let kind = meta.kind {
        records[last].inferredKind = kind
        runningKind = kind
      }
      if let safeModel {
        records[last].inferredModel = safeModel
        runningModel = safeModel
      }
    }

    private mutating func setLastTerminalState(_ state: CommittedTurnTerminalState) {
      guard !records.isEmpty else { return }
      records[records.count - 1].terminalState = state
    }
  }
}

/// 発言ジャンプバーの 1 セグメント（1 ターン）。
struct HarnessTurnSpineItem: Identifiable, Equatable {
  enum RunningLabel: Equatable {
    case running
    case waitingChild
    case waitingParent
    case waitingRecovery
  }

  enum Status: Equatable {
    case normal
    case running(RunningLabel)
    case waiting(count: Int)
    case failed
    case cancelled
  }

  /// ターン起点アイテムの ID（スクロール先・着地ハイライト対象）。
  let id: String
  let turnIndex: Int
  let promptExcerpt: String
  let precededByHandoff: Bool
  /// そのターンを実行したモデルと CLI。
  let modelPair: HarnessModelPairParts?
  let status: Status
  let workStepCount: Int
  let totalDiffStats: HarnessDiffStats?
  let failedStepCount: Int
  let durationMs: Int?
  /// 離散ターン重み（`1.0...2.8`）。セグメントの自然高さを決める。
  let weight: Double
}

/// 発話カードの着地ハイライト。`.lit` で保持し、`.fading` の開始時刻と長さからビューが残余を補間する。
struct HarnessTurnLandingHighlight: Equatable {
  enum Phase: Equatable {
    case lit
    case fading(startedAt: Date, duration: TimeInterval)
  }

  let anchorId: String
  let serial: UInt64
  let phase: Phase
}

/// 発言ジャンプバーの縦レイアウト。自然配置 → 比例圧縮 → ヒステリシス付きスライディングウィンドウの順に、
/// 合計高さを必ず `maxRailHeight` 以下へ収める純関数計算。
struct HarnessTurnSpineLayout: Equatable {
  enum Target: Hashable {
    case turn(Int)
    case overflowAbove(targetIndex: Int, hiddenCount: Int)
    case overflowBelow(targetIndex: Int, hiddenCount: Int)

    /// クリック・キー操作で移動するターン番号。
    var jumpIndex: Int {
      switch self {
      case .turn(let index): index
      case .overflowAbove(let index, _): index
      case .overflowBelow(let index, _): index
      }
    }
  }

  struct Slot: Equatable {
    let target: Target
    let minY: CGFloat
    let height: CGFloat

    var midY: CGFloat { minY + height / 2 }
    var maxY: CGFloat { minY + height }
  }

  let slots: [Slot]
  let totalHeight: CGFloat
  let windowStart: Int
  let windowEnd: Int

  static let empty = HarnessTurnSpineLayout(
    slots: [], totalHeight: 0, windowStart: 0, windowEnd: -1)

  /// 重みからの自然高さ（`round(14 + weight * 11)`）。
  static func naturalHeight(weight: Double) -> CGFloat {
    CGFloat((14 + weight * 11).rounded())
  }

  static func compute(
    items: [HarnessTurnSpineItem],
    activeIndex: Int?,
    previousWindowStart: Int?,
    forcedPreviewIndex: Int?,
    maxRailHeight: CGFloat
  ) -> HarnessTurnSpineLayout {
    guard !items.isEmpty, maxRailHeight > 0 else { return .empty }
    let metrics = Metrics(items: items)
    let all = 0...(items.count - 1)
    if metrics.height(of: all, gap: metrics.gap, handoffGap: metrics.handoffGap)
      <= maxRailHeight
    {
      return metrics.place(
        all, heights: metrics.natural, gap: metrics.gap, handoffGap: metrics.handoffGap)
    }
    if metrics.minimumHeight(of: all) <= maxRailHeight {
      return metrics.place(
        all, heights: metrics.compressedHeights(all, budget: maxRailHeight),
        gap: metrics.minGap, handoffGap: metrics.minHandoffGap)
    }
    let target = resolveTarget(
      count: items.count, activeIndex: activeIndex, forcedPreviewIndex: forcedPreviewIndex)
    let window = metrics.window(
      around: target, previousStart: previousWindowStart, maxRailHeight: maxRailHeight)
    return metrics.place(
      window, heights: metrics.compressedHeights(window, budget: maxRailHeight),
      gap: metrics.minGap, handoffGap: metrics.minHandoffGap)
  }

  private static func resolveTarget(
    count: Int, activeIndex: Int?, forcedPreviewIndex: Int?
  ) -> Int {
    if let forced = forcedPreviewIndex, (0..<count).contains(forced) { return forced }
    if let active = activeIndex, (0..<count).contains(active) { return active }
    return count - 1
  }

  /// レール内のローカル Y を必ずいずれか 1 スロットへ割り当てる（隣接スロット間はギャップ中央を境界とする）。
  /// ホバーとタップが同じ写像を使い、ギャップ上の空振りと背面貫通を防ぐ。
  func hitTarget(atLocalY y: CGFloat) -> Target? {
    guard !slots.isEmpty else { return nil }
    for (index, slot) in slots.enumerated().dropLast() {
      let boundary = (slot.maxY + slots[index + 1].minY) / 2
      if y < boundary { return slot.target }
    }
    return slots.last?.target
  }

  func slot(for target: Target) -> Slot? {
    slots.first { $0.target == target }
  }

  func slot(forTurn index: Int) -> Slot? {
    slot(for: .turn(index))
  }
}

extension HarnessTurnSpineLayout {
  fileprivate struct Metrics {
    let natural: [CGFloat]
    let handoffBefore: [Bool]
    let count: Int
    let gap = Theme.Layout.harnessTurnSpineSegmentGap
    let handoffGap = Theme.Layout.harnessTurnSpineHandoffGap
    let minGap = Theme.Layout.harnessTurnSpineSegmentMinGap
    let minHandoffGap = Theme.Layout.harnessTurnSpineHandoffMinGap
    let minHeight = Theme.Layout.harnessTurnSpineSegmentMinHeight
    let overflowHeight = Theme.Layout.harnessTurnSpineOverflowHeight

    init(items: [HarnessTurnSpineItem]) {
      natural = items.map { HarnessTurnSpineLayout.naturalHeight(weight: $0.weight) }
      handoffBefore = items.enumerated().map { $0.offset > 0 && $0.element.precededByHandoff }
      count = items.count
    }

    func gaps(of range: ClosedRange<Int>, gap: CGFloat, handoffGap: CGFloat) -> CGFloat {
      guard range.count > 1 else { return 0 }
      let handoffs = range.dropFirst().filter { handoffBefore[$0] }.count
      return CGFloat(range.count - 1) * gap + CGFloat(handoffs) * handoffGap
    }

    func height(of range: ClosedRange<Int>, gap: CGFloat, handoffGap: CGFloat) -> CGFloat {
      range.reduce(0) { $0 + natural[$1] } + gaps(of: range, gap: gap, handoffGap: handoffGap)
    }

    func indicatorsHeight(of range: ClosedRange<Int>) -> CGFloat {
      let unit = overflowHeight + minGap
      return (range.lowerBound > 0 ? unit : 0) + (range.upperBound < count - 1 ? unit : 0)
    }

    func minimumHeight(of range: ClosedRange<Int>) -> CGFloat {
      CGFloat(range.count) * minHeight + gaps(of: range, gap: minGap, handoffGap: minHandoffGap)
        + indicatorsHeight(of: range)
    }

    /// 最小高さの上へ、残り高さを自然高さとの差に比例して配る（上限は自然高さ）。
    func compressedHeights(_ range: ClosedRange<Int>, budget: CGFloat) -> [CGFloat] {
      let excess = max(0, budget - minimumHeight(of: range))
      let extras = range.map { max(0, natural[$0] - minHeight) }
      let totalExtra = extras.reduce(0, +)
      return extras.enumerated().map { offset, extra in
        let share = totalExtra > 0 ? excess * extra / totalExtra : 0
        return min(natural[range.lowerBound + offset], max(minHeight, floor(minHeight + share)))
      }
    }

    /// 前回ウィンドウにターゲットが収まる間はそれを維持し、外れたときだけターゲットを中心に組み直す。
    func window(
      around target: Int,
      previousStart: Int?,
      maxRailHeight: CGFloat
    ) -> ClosedRange<Int> {
      if let start = previousStart, (0..<count).contains(start) {
        var end = start
        while end + 1 < count, minimumHeight(of: start...(end + 1)) <= maxRailHeight {
          end += 1
        }
        if (start...end).contains(target) { return start...end }
      }
      var start = target
      var end = target
      var growDown = true
      while true {
        let down = end + 1 < count ? start...(end + 1) : nil
        let up = start > 0 ? (start - 1)...end : nil
        let preferred = growDown ? (down ?? up) : (up ?? down)
        let alternate = growDown ? up : down
        if let next = preferred, minimumHeight(of: next) <= maxRailHeight {
          start = next.lowerBound
          end = next.upperBound
        } else if let next = alternate, minimumHeight(of: next) <= maxRailHeight {
          start = next.lowerBound
          end = next.upperBound
        } else {
          break
        }
        growDown.toggle()
      }
      return start...end
    }

    func place(
      _ range: ClosedRange<Int>,
      heights: [CGFloat],
      gap: CGFloat,
      handoffGap: CGFloat
    ) -> HarnessTurnSpineLayout {
      var slots: [Slot] = []
      var y: CGFloat = 0
      if range.lowerBound > 0 {
        slots.append(
          Slot(
            target: .overflowAbove(
              targetIndex: range.lowerBound - 1, hiddenCount: range.lowerBound),
            minY: y, height: overflowHeight))
        y += overflowHeight + minGap
      }
      for (offset, index) in range.enumerated() {
        if offset > 0 {
          y += gap + (handoffBefore[index] ? handoffGap : 0)
        }
        slots.append(Slot(target: .turn(index), minY: y, height: heights[offset]))
        y += heights[offset]
      }
      if range.upperBound < count - 1 {
        y += minGap
        slots.append(
          Slot(
            target: .overflowBelow(
              targetIndex: range.upperBound + 1, hiddenCount: count - 1 - range.upperBound),
            minY: y, height: overflowHeight))
        y += overflowHeight
      }
      return HarnessTurnSpineLayout(
        slots: slots, totalHeight: y, windowStart: range.lowerBound, windowEnd: range.upperBound)
    }
  }
}
