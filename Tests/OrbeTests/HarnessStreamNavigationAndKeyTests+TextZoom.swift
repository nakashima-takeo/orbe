import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 文字サイズを変えたときの会話ストリームの位置と、画面ごとのキーの受け付け。
///
/// 壊れると何が起きるか。最新の回答を読んでいる最中に拡大すると、下端の手前へずれて追従が止まる。読み返している途中で
/// 変えると下端へ引き戻される。状態パネルで押した文字サイズのキーが、後で開いた会話の文字の大きさを変えている。Esc の後に
/// 文字サイズを変え、もう一度 Esc を押すと、実行中の作業が中断される。
extension HarnessStreamNavigationAndKeyTests {
  func testTextZoomKeepsTheBottomWhilePinned() throws {
    let model = makeKeyboardScrollModel(turnCount: 60, longTailCount: 2)
    let tracker = model.scrollTracker(for: "s1")
    let zoom = HarnessTextZoom()
    let (window, scrollView) = try mountStreamScrollWindow(
      model: model, height: 400, textZoom: zoom)
    defer { window.contentView = nil }
    XCTAssertTrue(model.handleFaceAction(.scrollToBottom))
    awaitBottomConvergence(window, model)

    let steps: [[HarnessTextZoom.Adjustment]] = [
      [.increase], [.increase, .increase, .increase], [.decrease], [.reset],
      [.decrease, .decrease],
    ]
    for step in steps {
      let before = zoom.percent
      step.forEach(zoom.adjust)
      settleKeyboardScroll(window)
      awaitBottomConvergence(window, model)
      settleKeyboardScroll(window)
      let label = "\(before) → \(zoom.percent)"
      XCTAssertTrue(isAtBottom(scrollView), label)
      XCTAssertTrue(tracker.isPinnedToBottom, label)
      XCTAssertEqual(tracker.isNearBottom, true, label)
      XCTAssertFalse(model.showsComposerLiveStatus, label)
    }
  }

  func testTextZoomDoesNotPullBackToTheBottomWhenAway() throws {
    let model = makeKeyboardScrollModel(turnCount: 60)
    let tracker = model.scrollTracker(for: "s1")
    let zoom = HarnessTextZoom()
    let (window, scrollView) = try mountStreamScrollWindow(
      model: model, height: 400, textZoom: zoom)
    defer { window.contentView = nil }
    XCTAssertTrue(model.handleFaceAction(.scrollToBottom))
    awaitBottomConvergence(window, model)
    for _ in 0..<4 {
      XCTAssertTrue(model.handleLocalKeyDown(.specialKey(.pageUp)))
      settleKeyboardScroll(window)
    }
    let turn = try XCTUnwrap(model.turnSpine.activeTurnIndex)

    for adjustment in [HarnessTextZoom.Adjustment.increase, .decrease, .decrease] {
      zoom.adjust(adjustment)
      settleKeyboardScroll(window, turns: 12)
      XCTAssertFalse(tracker.isPinnedToBottom, "\(zoom.percent)")
      XCTAssertFalse(isAtBottom(scrollView), "\(zoom.percent)")
      XCTAssertEqual(
        try XCTUnwrap(model.turnSpine.activeTurnIndex), turn, accuracy: 1, "\(zoom.percent)")
    }
  }

  func testTextZoomKeysAreIgnoredOnlyOnStatePanels() {
    var adjustments: [HarnessTextZoom.Adjustment] = []
    var actions = HarnessStreamActions.none
    actions.onAdjustTextZoom = { adjustments.append($0) }

    let panel = HarnessStreamModel.preview(screenMode: .statePanel(.dormant), actions: actions)
    XCTAssertFalse(panel.handleFaceAction(.adjustTextZoom(.increase)))
    XCTAssertEqual(adjustments, [])

    for mode in [HarnessStreamScreenMode.draft(banner: nil), .stream(banner: nil)] {
      let model = HarnessStreamModel.preview(screenMode: mode, actions: actions)
      XCTAssertTrue(model.handleFaceAction(.adjustTextZoom(.increase)))
      XCTAssertTrue(model.handleFaceAction(.adjustTextZoom(.reset)))
    }
    XCTAssertEqual(adjustments, [.increase, .reset, .increase, .reset])
  }

  func testTextZoomKeyCancelsTheWaitForASecondEscape() {
    let model = HarnessStreamModel.preview(screenMode: .stream(banner: nil))
    XCTAssertFalse(model.composer.handleInterruptEscape(), "1 回目の Esc は中断しない")
    XCTAssertTrue(model.handleFaceAction(.adjustTextZoom(.increase)))
    XCTAssertFalse(model.composer.handleInterruptEscape(), "次の Esc は 1 回目として数え直す")
  }
}
