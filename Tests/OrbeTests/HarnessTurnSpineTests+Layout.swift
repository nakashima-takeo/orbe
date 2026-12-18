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
    XCTAssertEqual(compressed.slots[3].minY - compressed.slots[2].maxY, 7, "圧縮時は 3pt＋4pt")
  }

  /// 長大会話は末尾側のウィンドウで始まり、ウィンドウ内のターゲット移動では区間を維持する。
  func testLongConversationWindowKeepsRangeWhileTargetStaysInside() {
    let items = spineItems(count: 100, handoffAt: [40])
    let bottom = HarnessTurnSpineLayout.compute(
      items: items, activeIndex: 99, previousWindowStart: nil, forcedPreviewIndex: nil,
      maxRailHeight: 400)
    XCTAssertEqual(bottom.windowEnd, 99)
    XCTAssertGreaterThan(bottom.windowStart, 0)
    XCTAssertEqual(
      bottom.slots.first?.target,
      .overflowAbove(targetIndex: bottom.windowStart - 1, hiddenCount: bottom.windowStart))

    let inside = bottom.windowStart + 2
    let kept = HarnessTurnSpineLayout.compute(
      items: items, activeIndex: inside, previousWindowStart: bottom.windowStart,
      forcedPreviewIndex: nil, maxRailHeight: 400)
    XCTAssertEqual(kept.windowStart, bottom.windowStart, "ウィンドウ内のクリックで区間が動かない")
    XCTAssertEqual(kept.slot(forTurn: inside), bottom.slot(forTurn: inside), "クリック先がポインタ下から逃げない")
  }

  /// 件数・高さ・現在ターン・前回ウィンドウ・固定プレビューのどの組み合わせでも、レールは高さ内に収まり、
  /// 各スロットは最小 10pt を保ち、優先ターゲット（固定プレビュー、無ければ現在ターン）は必ずレール上にある。
  func testRailFitsHeightKeepsMinimumSlotAndShowsTarget() {
    // ビューがバーを出す最小の面（高さ 140pt）から上下余白を引いた高さが、レールに渡る最小値。
    let smallestRail =
      Theme.Layout.harnessTurnSpineMinContainerHeight
      - 2 * Theme.Layout.harnessTurnSpineVerticalMargin
    for count in [2, 7, 30, 61, 100, 150] {
      let items = spineItems(count: count, handoffAt: Set(stride(from: 3, to: count, by: 7)))
      for maxRailHeight in [smallestRail, 140, 260, 452, 900] {
        let previous = HarnessTurnSpineLayout.compute(
          items: items, activeIndex: count - 1, previousWindowStart: nil, forcedPreviewIndex: nil,
          maxRailHeight: maxRailHeight)
        let cases: [(active: Int, forced: Int?)] = [
          (0, nil), (count / 2, nil), (count - 1, nil), (count - 1, 1),
        ]
        for (active, forced) in cases {
          let layout = HarnessTurnSpineLayout.compute(
            items: items, activeIndex: active, previousWindowStart: previous.windowStart,
            forcedPreviewIndex: forced, maxRailHeight: maxRailHeight)
          let label = "count=\(count) rail=\(maxRailHeight) active=\(active) forced=\(forced ?? -1)"
          XCTAssertLessThanOrEqual(layout.totalHeight, maxRailHeight, label)
          XCTAssertTrue(layout.slots.allSatisfy { $0.height >= 10 }, label)
          XCTAssertNotNil(layout.slot(forTurn: forced ?? active), label)
        }
      }
    }
  }

  /// 上下端インジケータを押し続けると、毎回半ウィンドウ分ずつ進んで先頭・末尾の両方へ到達できる。
  func testOverflowStepsReachBothEnds() {
    let items = spineItems(count: 100, handoffAt: [])
    func pressEdgeRepeatedly(from first: Int, upward: Bool) -> (HarnessTurnSpineLayout, Int) {
      var active = first
      var start: Int?
      var presses = 0
      while true {
        let layout = HarnessTurnSpineLayout.compute(
          items: items, activeIndex: active, previousWindowStart: start, forcedPreviewIndex: nil,
          maxRailHeight: 300)
        start = layout.windowStart
        let edge = upward ? layout.slots.first?.target : layout.slots.last?.target
        guard let edge, presses < 20 else { return (layout, presses) }
        if case .turn = edge { return (layout, presses) }
        active = edge.jumpIndex
        presses += 1
      }
    }
    let (top, upPresses) = pressEdgeRepeatedly(from: 99, upward: true)
    XCTAssertEqual(top.windowStart, 0, "上端インジケータの連打で先頭へ届く")
    XCTAssertLessThan(upPresses, 10, "半ウィンドウずつ進むので少ない操作で届く")
    let (bottom, downPresses) = pressEdgeRepeatedly(from: 0, upward: false)
    XCTAssertEqual(bottom.windowEnd, 99, "下端インジケータの連打で末尾へ届く")
    XCTAssertLessThan(downPresses, 10)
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
        precededByHandoff: handoffAt.contains(index),
        modelPair: .modelPair(kind: .claude, model: nil),
        status: .normal,
        workStepCount: index % 4, totalDiffStats: nil, failedStepCount: 0, durationMs: nil,
        weight: 1.0 + Double(index % 4) * 0.25)
    }
  }
}
