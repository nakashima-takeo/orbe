import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 送信と `↓ 最新へ` による末尾への移動が、下端の手前で止まらないことを守る。
///
/// 壊れると何が起きるか。上へスクロールしている途中で送信すると、末尾へ移動せず以後の回答にも追従しない。
/// Reduce Motion が有効なとき、`↓ 最新へ` を何度押しても末尾に届かない。
extension HarnessStreamNavigationAndKeyTests {
  /// 手動スクロール中の末尾への明示移動は、同じランループのターンに自動追従が重なっても末尾へ着地して下端ピンを保つ。
  func testExplicitBottomJumpSurvivesAutoFollowInSameTurnDuringManualScrolling() throws {
    let model = makeKeyboardScrollModel(turnCount: 60, longTailCount: 4)
    let tracker = model.scrollTracker(for: "s1")
    let (window, scrollView) = try mountStreamScrollWindow(model: model, height: 400)
    defer { window.contentView = nil }
    XCTAssertTrue(model.handleFaceAction(.scrollToTop))
    settleKeyboardScroll(window)
    sendTrackpadScroll(to: scrollView, dy: 0, phase: .began)
    sendTrackpadScroll(to: scrollView, dy: -200, phase: .changed)
    awaitKeyboardScroll(window, "前提: 手動スクロール中になる") {
      tracker.scrollLatch?.isUserScrolling == true
    }

    model.scrollToBottom(in: "s1")
    let explicitSerial = model.sessionStates["s1"]?.scrollRequest?.serial
    model.autoScrollToBottomIfPinned(in: "s1")
    XCTAssertNotEqual(
      model.sessionStates["s1"]?.scrollRequest?.serial, explicitSerial,
      "前提: 自動追従が未消費の要求を置き換える")
    awaitBottomConvergence(window, model)
    XCTAssertTrue(isAtBottom(scrollView))
    XCTAssertTrue(tracker.isPinnedToBottom)

    sendTrackpadScroll(to: scrollView, dy: 0, phase: .ended)
    settleKeyboardScroll(window)
    XCTAssertTrue(isAtBottom(scrollView))
    XCTAssertTrue(tracker.isPinnedToBottom)
  }

  /// Reduce Motion で即時移動になる `↓ 最新へ` も、長い回答が続く会話の末尾へ 1 回で着地する。
  func testLatestButtonLandsAtBottomWithReduceMotion() throws {
    let model = makeKeyboardScrollModel(turnCount: 60, longTailCount: 4)
    let tracker = model.scrollTracker(for: "s1")
    let (window, scrollView) = try mountStreamScrollWindow(
      model: model, height: 400, reduceMotion: true)
    defer { window.contentView = nil }
    XCTAssertTrue(model.handleFaceAction(.scrollToTop))
    awaitKeyboardScroll(window, "前提: 先頭で ↓ 最新へ が表示される") {
      scrollView.contentView.bounds.minY <= 1 && model.showsComposerLiveStatus
    }

    model.jumpToBottom()
    XCTAssertEqual(
      model.sessionStates["s1"]?.scrollRequest?.animated, true, "前提: クリックと同じ要求を出す")
    awaitBottomConvergence(window, model)
    XCTAssertTrue(isAtBottom(scrollView))
    XCTAssertTrue(tracker.isPinnedToBottom)
    XCTAssertFalse(model.showsComposerLiveStatus)
  }
}
