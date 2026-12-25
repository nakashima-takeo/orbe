import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessStreamNavigationAndKeyTests {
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
