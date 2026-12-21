import Foundation
import XCTest

@testable import Orbe

/// 自動引き継ぎ・全候補枯渇の表示（枯渇ログのドットと展開行・境界線の契機と理由・同一 CLI の切替注記・
/// 回復待ちと停止のバナー）を守る。
///
/// 壊れると何が起きるか: 解消した待機が過去ログで待機中のまま残る、どの候補がなぜ使えなかったかが読めない、
/// 自動の切替が手動と区別できない、子の回復待ちに親画面から気づけず開けない、停止の理由が示されない。
extension HarnessStreamStateAndMappingTests {
  private static let fallbackNow = Date(timeIntervalSince1970: 1_800_000_000)
  private static let ja = LocalizationStore(language: .ja)

  private static func millis(after minutes: Int) -> Int64 {
    HarnessConversationPersistence.millis(
      fallbackNow.addingTimeInterval(TimeInterval(minutes * 60)))
  }

  private static let exhaustedDetail = HarnessFallbackExhaustedDetail(
    earliestRecoveryAtMs: millis(after: 42),
    candidates: [
      .init(
        kind: .claude, model: "claude-opus-4-7",
        reason: .quotaExhausted(poolLabel: "5h", resetAtMs: millis(after: 42))),
      .init(
        kind: .codex, model: "gpt-5.4",
        reason: .thresholdReached(
          poolLabel: "5h", thresholdPercent: 95, resetAtMs: millis(after: 72))),
      .init(kind: .agy, model: "gemini-4-neon", reason: .poolReserved),
    ])

  private func mapLogs(
    _ entries: [HarnessEntry], isRoot: Bool = true, isWaitingRecovery: Bool
  ) throws -> [HarnessStreamLogItem] {
    var context = makeMapperContext(isRoot: isRoot, sessions: [])
    context.isWaitingRecovery = isWaitingRecovery
    return try HarnessStreamEntryMapper.mapCommitted(entries, context: context).items.compactMap {
      if case .log = $0.kind { return try unwrapLog($0) }
      return nil
    }
  }

  private func resolve(_ text: HarnessDisplayText?) -> String? {
    text?.resolve(with: Self.ja, now: Self.fallbackNow)
  }

  /// 回復待ちの枯渇ログは、解消前の最新の待機ログで表示中セッションが待機中のときだけ待機中ドットを出し、
  /// それ以外は待機済に落とす。展開行は候補ごとに番号・モデル対（`<cli>-` 接頭辞を除く）・理由・残り時間を並べる。
  func testFallbackExhaustedLogDotFollowsOpenWaitAndListsCandidates() throws {
    let waiting = HarnessEntry.fallbackExhausted(
      .init(mode: .waitingRecovery, detail: Self.exhaustedDetail))

    let open = try XCTUnwrap(try mapLogs([waiting], isWaitingRecovery: true).first)
    XCTAssertEqual(open.dot, .waiting)
    XCTAssertEqual(resolve(open.verb), "待機")
    XCTAssertEqual(resolve(open.main), "利用可能なフォールバック候補がありません")
    XCTAssertEqual(resolve(open.note), "最短 42m")
    XCTAssertEqual(
      open.bodyBlocks.compactMap {
        if case .detailLine(let text) = $0 { return resolve(text) }
        return nil
      },
      [
        "1. opus-4-7 (claude) — 5h 上限（42m）",
        "2. gpt-5.4 (codex) — 5h 95% 到達（1h 12m）",
        "3. gemini-4-neon (agy) — 温存中",
      ])

    let settledByState = try XCTUnwrap(try mapLogs([waiting], isWaitingRecovery: false).first)
    XCTAssertEqual(settledByState.dot, .idle)
    XCTAssertEqual(resolve(settledByState.verb), "待機済")

    let resumed = try mapLogs(
      [
        waiting,
        .model(.init(result: .switched, requested: "b", current: "b", options: [], error: nil)),
      ],
      isWaitingRecovery: true)
    XCTAssertEqual(resumed.first?.dot, .idle, "後続に切替があれば過去ログは待機中を残さない")

    let laterWait = try mapLogs([waiting, waiting], isWaitingRecovery: true)
    XCTAssertEqual(laterWait.map(\.dot), [.idle, .waiting], "待機中ドットは最新の待機ログだけ")
  }

  /// 即停止の枯渇ログと、全候補枯渇で止めた配信済みターンの失敗は、同じ停止の 1 行ログで示す。
  func testExhaustedStopLogsShareStoppedPresentation() throws {
    let stopped = try mapLogs(
      [
        .fallbackExhausted(.init(mode: .stopped, detail: Self.exhaustedDetail)),
        .outcome(.failed(reason: "停止", waits: [], fallbackExhausted: Self.exhaustedDetail)),
      ],
      isWaitingRecovery: false)
    XCTAssertEqual(stopped.map(\.dot), [.failure, .failure])
    XCTAssertEqual(stopped.map { resolve($0.verb) }, ["停止", "停止"])
    XCTAssertEqual(stopped.map(\.bodyBlocks.count), [3, 3])
  }

  /// 境界線は自動引き継ぎの契機ラベルと理由を持ち（親は自動引き継ぎ、役割ありの子は役割の何番目の候補か）、
  /// 手動の切替は理由を持たない。役割なしの子も続きを開ける子として示す。
  func testParentHandoffReasonForRootChildAndManual() throws {
    let meta = HarnessHandoffReasonMeta(
      poolLabel: "5h", thresholdPercent: nil, resetAtMs: Self.millis(after: 42),
      recoveredFromWait: false, candidateRank: 2)
    let entry = HarnessParentHandoffEntry(
      fromKind: .claude, fromModel: "opus-4-7", toKind: .codex, toModel: "gpt-5.4",
      recentTurnCount: 2, changedFiles: [], totalChangedFileCount: 0,
      resumableChildren: [.init(id: "s3", role: nil, kind: .codex, model: "gpt-5.4")],
      totalResumableChildCount: 1)
    let automatic = entry.withReason(trigger: .quotaExhausted, meta: meta)

    var rootContext = makeMapperContext(sessions: [])
    let root = HarnessStreamEntryMapper.mapParentHandoff(
      id: "h", entry: automatic, context: rootContext)
    let rootReason = try XCTUnwrap(root.reason)
    XCTAssertEqual(rootReason.labelKey, .harnessHandoffTriggerQuota)
    XCTAssertEqual(
      rootReason.text(now: Self.fallbackNow, localization: Self.ja),
      "claude の 5h 枠上限（回復 42m）により自動引き継ぎ")
    XCTAssertNil(root.resumableChildren.first?.role)

    var childContext = makeMapperContext(isRoot: false, sessions: [])
    childContext.sessionRole = "implementer"
    let child = try XCTUnwrap(
      HarnessStreamEntryMapper.mapParentHandoff(id: "h", entry: automatic, context: childContext)
        .reason)
    XCTAssertEqual(
      child.text(now: Self.fallbackNow.addingTimeInterval(3_600), localization: Self.ja),
      "claude の 5h 枠上限により、役割 implementer の第 2 候補へ引き継ぎ", "回復時刻を過ぎれば残り時間を添えない")

    rootContext.sessionRole = nil
    XCTAssertNil(
      HarnessStreamEntryMapper.mapParentHandoff(id: "h", entry: entry, context: rootContext).reason)
  }

  /// プラグイン修飾の役割名（最大 129 B）は、続きを開ける子と引き継ぎ理由で途中を切らずに示す。
  func testParentHandoffKeepsLongestQualifiedRoleName() throws {
    let segment = String(repeating: "a", count: HarnessIdentifier.maxSegmentBytes)
    let longest = "\(segment):\(segment)"
    let entry = HarnessParentHandoffEntry(
      fromKind: .claude, fromModel: "opus-4-7", toKind: .codex, toModel: "gpt-5.4",
      recentTurnCount: 1, changedFiles: [], totalChangedFileCount: 0,
      resumableChildren: [.init(id: "s3", role: longest, kind: .codex, model: "gpt-5.4")],
      totalResumableChildCount: 1
    ).withReason(
      trigger: .quotaExhausted,
      meta: HarnessHandoffReasonMeta(
        poolLabel: "5h", thresholdPercent: nil, resetAtMs: nil, recoveredFromWait: false,
        candidateRank: 1))

    var context = makeMapperContext(isRoot: false, sessions: [])
    context.sessionRole = longest
    let mapped = HarnessStreamEntryMapper.mapParentHandoff(id: "h", entry: entry, context: context)
    XCTAssertEqual(mapped.resumableChildren.first?.role, longest)
    let reason = try XCTUnwrap(mapped.reason)
    XCTAssertTrue(
      reason.text(now: Self.fallbackNow, localization: Self.ja).contains(longest),
      "引き継ぎ理由に役割名の全文を含む")
  }

  /// 同一 CLI の自動のモデル切替は、静かな 1 行ログの注記に契機を添える。
  func testAutomaticModelSwitchNoteCarriesTrigger() throws {
    let logs = try mapLogs(
      [
        .model(
          .init(
            result: .switched, requested: "b", current: "b", options: [], error: nil,
            trigger: .thresholdReached)),
        .model(.init(result: .switched, requested: "c", current: "c", options: [], error: nil)),
      ],
      isWaitingRecovery: false)
    let switched = L10n.string(.harnessLogNoteModelSwitched, .ja)
    XCTAssertEqual(logs.map { resolve($0.note) }, ["\(switched) · しきい値切替", switched])
  }
}
