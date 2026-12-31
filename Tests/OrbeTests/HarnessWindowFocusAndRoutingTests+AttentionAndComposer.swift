import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessWindowFocusAndRoutingTests {
  func testAttentionJumpLandsOnInquiryDockAndSurvivesNextTickReconfirm() throws {
    let env = try makeLiveHarnessWindow(withWorkerAgent: true)
    let (wc, window, harnessTab, _, stream, hub) = (
      env.wc, env.window, env.tab, env.body, env.stream, env.hub
    )
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }

    wc.session.select(.tab(wc.current.tabs[0]))
    let call = try Support.toolLine(
      "Agent", ["agent": "worker", "prompt": "!permission child-attention"])
    hub.submitHuman(call)
    let inq = try Support.waitForPermission(in: hub, title: "child-attention")
    pumpMain(
      until: {
        wc.session.attention.refresh()
        return wc.attentionStore.rows.contains {
          $0.source == .tab(harnessTab.id) && $0.state == "waiting"
            && $0.inquirySessionId == inq.sessionId
        }
      },
      timeout: Support.timeout, "waiting の Attention 行が立つ")
    let row = try XCTUnwrap(
      wc.attentionStore.rows.first { $0.source == .tab(harnessTab.id) && $0.state == "waiting" })

    wc.showAttentionPalette()
    XCTAssertEqual(wc.model.overlay, .attentionPalette)
    let palette = try XCTUnwrap(wc.model.attentionPalette)
    palette.onFocusRow?(row)

    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return stream.focusCoordinator.dockFocusView?.window != nil
          && window.firstResponder === stream.focusCoordinator.dockFocusView
      },
      timeout: Support.timeout, "Attention ジャンプ後に確認ドックへ着地する")
    flush(window)
    nextTurn()
    window.contentView?.layoutSubtreeIfNeeded()

    XCTAssertEqual(wc.model.overlay, .none)
    XCTAssertTrue(wc.activeTab === harnessTab)
    XCTAssertEqual(stream.activeDisplayedSessionId, inq.sessionId, "問い合わせ元セッションへ切り替わる")
    XCTAssertEqual(stream.inquiryDock.activeInquiry?.id, inq.id)
    XCTAssertEqual(stream.focusCoordinator.preferredRegion, .inquiryDock)
    XCTAssertTrue(
      window.firstResponder === stream.focusCoordinator.dockFocusView,
      "次 tick の reconfirmFocusNextTick でも確認ドックから入力欄へ奪い返されない")
  }
}
