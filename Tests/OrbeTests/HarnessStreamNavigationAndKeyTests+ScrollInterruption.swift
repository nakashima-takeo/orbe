import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessStreamNavigationAndKeyTests {
  func testInteractingToAnimatingTurnJumpDoesNotRestoreBottomPin() throws {
    let sessions = [
      HarnessStreamSessionSummary(
        id: "s1", seq: 1, kind: .claude, parentId: nil, agent: nil, agentSource: nil,
        model: "claude-opus-4-6", state: .working)
    ]
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: sessions,
      entriesBySession: ["s1": makeScrollBoundaryEntries(messageCount: 12)])
    let tracker = model.scrollTracker(for: "s1")

    let (window, scrollView) = try mountStreamScrollWindow(model: model)
    defer { window.contentView = nil }

    model.updateBottomPin(true, in: "s1")
    requestAutoFollow(model)
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return model.sessionStates["s1"]?.scrollRequest == nil && self.isAtBottom(scrollView)
      },
      timeout: Support.timeout, "下端へピンする")
    XCTAssertTrue(tracker.isPinnedToBottom, "前提: 下端ピン有効状態から検証する")

    tracker.lastJumpedTurnIndex = 0
    sendTrackpadScroll(to: scrollView, dy: 1, phase: .began)
    pumpMain(
      until: { tracker.lastJumpedTurnIndex == nil }, timeout: Support.timeout,
      ".interacting 突入で onUserScrollStart が呼ばれる")
    XCTAssertTrue(isAtBottom(scrollView), "前提: ターンジャンプ発行時点ではまだ下端にいる")

    model.jumpTurn(.previous)
    XCTAssertFalse(tracker.isPinnedToBottom)
    XCTAssertNotNil(model.sessionStates["s1"]?.scrollRequest, "jumpTurn が scrollRequest を発行する")
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return model.sessionStates["s1"]?.scrollRequest == nil
      },
      timeout: Support.timeout, "interacting 中の animated ターンジャンプ要求が消費される")
    flush(window)
    nextTurn()
    XCTAssertFalse(
      tracker.isPinnedToBottom,
      "interacting -> animating 遷移で下端ピンが true へ誤復帰しない")
    sendTrackpadScroll(to: scrollView, dy: 0, phase: .ended)
    flush(window)
  }

  func testManualScrollInterruptedByJumpToTopDoesNotRestoreBottomPin() throws {
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: [liveScrollSummary(state: .working)],
      entriesBySession: ["s1": [.message(text: "短い回答")]],
      previewNow: Date(timeIntervalSince1970: 1_700_000_042))
    let tracker = model.scrollTracker(for: "s1")
    let (window, scrollView) = try mountStreamScrollWindow(model: model, height: 400)
    defer { window.contentView = nil }
    awaitKeyboardScroll(window, "前提: 下端内と実測される") { tracker.isNearBottom == true }
    func beginManualScroll() {
      sendTrackpadScroll(to: scrollView, dy: 1, phase: .began)
      awaitKeyboardScroll(window, "前提: 手動スクロール中になる") {
        tracker.scrollLatch?.isUserScrolling == true
      }
    }
    func endManualScroll() {
      sendTrackpadScroll(to: scrollView, dy: 0, phase: .ended)
      awaitKeyboardScroll(window, "手動スクロールが終わる") {
        tracker.scrollLatch?.isUserScrolling == false
      }
      settleKeyboardScroll(window)
    }

    beginManualScroll()
    XCTAssertTrue(model.handleFaceAction(.scrollToTop))
    endManualScroll()
    XCTAssertTrue(isAtBottom(scrollView), "前提: 下端内で終わる")
    XCTAssertFalse(tracker.isPinnedToBottom)

    beginManualScroll()
    endManualScroll()
    XCTAssertTrue(tracker.isPinnedToBottom)
  }
}
