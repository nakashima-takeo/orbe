import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

struct ObservedSessionStreamHost: View {
  let model: HarnessStreamModel

  var body: some View {
    HarnessSessionStreamView(data: model.makeSessionStreamData(), liveStream: model)
  }
}

extension HarnessStreamNavigationAndKeyTests {
  /// 稼働中セッションの実スクロール往復で、最下部表示中はコンポーザー上段の進行中行が非表示、
  /// 上スクロール離脱時にのみ表示へ転じ、`jumpToBottom()` で最下部へ復帰すると再び消えることを守る。
  func testLiveStreamScrollAwayShowsComposerLiveStatusAndJumpToBottomHidesIt() throws {
    let sessions = [
      HarnessStreamSessionSummary(
        id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
        model: "claude-opus-4-6", state: .working, isConnected: true)
    ]
    let model = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), sessions: sessions,
      entriesBySession: ["s1": makeScrollBoundaryEntries(messageCount: 16)],
      previewNow: Date(timeIntervalSince1970: 1_700_000_042))
    let tracker = model.scrollTracker(for: "s1")

    let (window, scrollView) = try mountStreamScrollWindow(model: model)
    defer { window.contentView = nil }

    // 1. 最下部到達時はコンポーザー上段の進行中行は非表示。
    model.requestScroll(
      to: HarnessSessionStreamView.bottomAnchorId, anchor: .bottom, animated: false, in: "s1")
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return self.isAtBottom(scrollView) && tracker.isNearBottom == true
      },
      timeout: Support.timeout, "最下部へ到達する")
    XCTAssertFalse(model.showsComposerLiveStatus, "最下部表示中はコンポーザー上段の進行中行を出さない")

    // 2. 手動で十分上へスクロールして離脱するとコンポーザー上段の進行中行が現れる。
    sendTrackpadScroll(to: scrollView, dy: 0, phase: .began)
    for _ in 0..<8 {
      sendTrackpadScroll(to: scrollView, dy: 40, phase: .changed)
      flush(window)
    }
    sendTrackpadScroll(to: scrollView, dy: 0, phase: .ended)
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return !self.isAtBottom(scrollView) && model.showsComposerLiveStatus
      },
      timeout: Support.timeout, "上スクロール離脱でコンポーザー上段の進行中行が現れる")
    XCTAssertFalse(tracker.isPinnedToBottom)

    // 3. jumpToBottom() で最下部へ復帰すると再びコンポーザー上段の進行中行が消える。
    model.jumpToBottom()
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return self.isAtBottom(scrollView) && !model.showsComposerLiveStatus
      },
      timeout: Support.timeout, "jumpToBottom() で最下部へ復帰しコンポーザー上段が消える")
    XCTAssertTrue(tracker.isPinnedToBottom)
  }
}
