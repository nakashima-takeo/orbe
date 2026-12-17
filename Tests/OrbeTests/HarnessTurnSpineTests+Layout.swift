import CoreGraphics
import XCTest

@testable import Orbe

/// 発言ジャンプバーの縦レイアウト（自然配置・比例圧縮・ヒステリシス付きウィンドウ）と単一ヒット写像、
/// 現在ターン解決の優先順を守る。
extension HarnessTurnSpineTests {
  /// 収まるときは自然高さと親切替の追加ギャップで並べ、収まらないときは最小 10pt を保って高さ内へ圧縮する。
  func testNaturalPlacementThenProportionalCompression() {
    let items = spineItems(count: 6, handoffAt: [3])
    let natural = HarnessTurnSpineLayout.compute(
      items: items, activeIndex: nil, previousWindowStart: nil, forcedPreviewIndex: nil,
      maxRailHeight: 600)
    XCTAssertEqual(natural.slots.count, 6)
    XCTAssertEqual(natural.slots[3].minY - natural.slots[2].maxY, 10, "親切替は 5pt＋5pt のギャップ")
    XCTAssertEqual(natural.slots[1].minY - natural.slots[0].maxY, 5)

    let compressed = HarnessTurnSpineLayout.compute(
      items: items, activeIndex: nil, previousWindowStart: nil, forcedPreviewIndex: nil,
      maxRailHeight: 120)
    XCTAssertEqual(compressed.slots.count, 6, "最小高さで全件が収まる間はウィンドウ化しない")
    XCTAssertLessThanOrEqual(compressed.totalHeight, 120)
    XCTAssertTrue(compressed.slots.allSatisfy { $0.height >= 10 })
    XCTAssertEqual(compressed.slots[3].minY - compressed.slots[2].maxY, 7, "圧縮時は 3pt＋4pt")
  }

  /// 長大会話は高さ内のウィンドウへ収め、ウィンドウ内のターゲット移動では区間を維持し、外れたら組み直す。
  func testLongConversationWindowKeepsRangeAndIncludesForcedPreview() throws {
    let items = spineItems(count: 100, handoffAt: [40])
    let bottom = HarnessTurnSpineLayout.compute(
      items: items, activeIndex: 99, previousWindowStart: nil, forcedPreviewIndex: nil,
      maxRailHeight: 400)
    XCTAssertLessThanOrEqual(bottom.totalHeight, 400)
    XCTAssertEqual(bottom.windowEnd, 99)
    XCTAssertGreaterThan(bottom.windowStart, 0)
    XCTAssertEqual(
      bottom.slots.first?.target,
      .overflowAbove(targetIndex: bottom.windowStart - 1, hiddenCount: bottom.windowStart))
    XCTAssertTrue(bottom.slots.allSatisfy { $0.height >= 10 })

    let inside = bottom.windowStart + 2
    let kept = HarnessTurnSpineLayout.compute(
      items: items, activeIndex: inside, previousWindowStart: bottom.windowStart,
      forcedPreviewIndex: nil, maxRailHeight: 400)
    XCTAssertEqual(kept.windowStart, bottom.windowStart, "ウィンドウ内のクリックで区間が動かない")
    XCTAssertEqual(kept.slot(forTurn: inside), bottom.slot(forTurn: inside), "クリック先がポインタ下から逃げない")

    let forced = HarnessTurnSpineLayout.compute(
      items: items, activeIndex: 99, previousWindowStart: bottom.windowStart,
      forcedPreviewIndex: 5, maxRailHeight: 400)
    XCTAssertNotNil(forced.slot(forTurn: 5), "固定プレビュー対象は必ずウィンドウ内")
    XCTAssertLessThanOrEqual(forced.totalHeight, 400)
  }

  /// 上端インジケータを押し続けると、毎回半ウィンドウ分ずつ遡って先頭ターンへ到達できる。
  func testOverflowStepReachesFirstTurn() throws {
    let items = spineItems(count: 100, handoffAt: [])
    var active = 99
    var start: Int?
    var steps = 0
    while steps < 20 {
      let layout = HarnessTurnSpineLayout.compute(
        items: items, activeIndex: active, previousWindowStart: start, forcedPreviewIndex: nil,
        maxRailHeight: 300)
      start = layout.windowStart
      guard case .overflowAbove(let target, _) = layout.slots.first?.target else { break }
      active = target
      steps += 1
    }
    XCTAssertEqual(start, 0, "上端インジケータの連打で先頭へ届く")
    XCTAssertLessThan(steps, 10, "半ウィンドウずつ進むので少ない操作で届く")
  }

  /// ホバーとタップが共有するヒット写像は、ギャップを隣接スロット間の中央で分け、帯の外側も端のスロットへ寄せる。
  func testHitTargetSplitsGapsAtMidpoint() throws {
    let layout = HarnessTurnSpineLayout.compute(
      items: spineItems(count: 3, handoffAt: []), activeIndex: nil, previousWindowStart: nil,
      forcedPreviewIndex: nil, maxRailHeight: 600)
    let first = try XCTUnwrap(layout.slot(forTurn: 0))
    let second = try XCTUnwrap(layout.slot(forTurn: 1))
    let mid = (first.maxY + second.minY) / 2
    XCTAssertEqual(layout.hitTarget(atLocalY: mid - 0.5), .turn(0))
    XCTAssertEqual(layout.hitTarget(atLocalY: mid + 0.5), .turn(1))
    XCTAssertEqual(layout.hitTarget(atLocalY: -10), .turn(0))
    XCTAssertEqual(layout.hitTarget(atLocalY: 10_000), .turn(2))
  }

  /// 現在ターンはジャンプ直後 → 実測下端到達 → 最上可視 → 未計測時のフォールバックの順で決まる。
  func testResolveActiveTurnIndexOrder() {
    func resolve(
      jumped: Int? = nil, nearBottom: Bool? = nil, top: Int? = nil, fallbackToBottom: Bool = false
    ) -> Int? {
      HarnessTurnSpineBuilder.resolveActiveTurnIndex(
        turnCount: 5, lastJumpedTurnIndex: jumped, isNearBottom: nearBottom,
        topVisibleTurnIndex: top, fallbackToBottom: fallbackToBottom)
    }
    XCTAssertEqual(resolve(jumped: 2, nearBottom: true, top: 0), 2)
    XCTAssertEqual(resolve(nearBottom: true, top: 0), 4)
    XCTAssertEqual(resolve(nearBottom: false, top: 1), 1)
    XCTAssertEqual(resolve(nearBottom: false, top: 9), 4, "範囲外は末尾へ丸める")
    XCTAssertEqual(resolve(fallbackToBottom: true), 4, "未計測のライブ追従中は末尾")
    XCTAssertEqual(resolve(fallbackToBottom: false), 0, "未計測の過去ログは先頭")
    XCTAssertEqual(resolve(nearBottom: false, fallbackToBottom: true), 0, "計測済みなら追従方針に頼らない")
    XCTAssertNil(
      HarnessTurnSpineBuilder.resolveActiveTurnIndex(
        turnCount: 0, lastJumpedTurnIndex: nil, isNearBottom: nil, topVisibleTurnIndex: nil,
        fallbackToBottom: true))
  }

  func spineItems(count: Int, handoffAt: Set<Int>) -> [HarnessTurnSpineItem] {
    (0..<count).map { index in
      HarnessTurnSpineItem(
        id: "c-\(index)", turnIndex: index, promptExcerpt: "t\(index)",
        precededByHandoff: handoffAt.contains(index), cliMeta: "claude", status: .normal,
        workStepCount: index % 4, totalDiffStats: nil, failedStepCount: 0, durationMs: nil,
        weight: 1.0 + Double(index % 4) * 0.25)
    }
  }
}
