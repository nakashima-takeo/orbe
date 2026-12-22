import AppKit
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `⌘⌘` Attention ジャンプ後の確認ドック着地維持（`dismissPalette()` → 次 tick `reconfirmFocusNextTick()`）を守る。
extension HarnessWindowFocusAndRoutingTests {
  /// `⌘⌘` Attention パレットから子セッションの待ち行を選ぶと、対象セッション切替・該当問い合わせ選択・
  /// 確認ドック着地が行われ、パレット閉鎖後の次 tick `reconfirmFocusNextTick()` でも入力欄へ奪い返されない。
  func testAttentionJumpLandsOnInquiryDockAndSurvivesNextTickReconfirm() throws {
    let env = try makeLiveHarnessWindow(withWorkerRole: true)
    let (wc, window, harnessTab, _, stream, hub) = (
      env.wc, env.window, env.tab, env.body, env.stream, env.hub
    )
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    // 背面タブにしてから子セッション s2 の許可待ちを発生させる。
    wc.select(.tab(wc.current.tabs[0]))
    let call = try Support.toolLine(
      "Agent", ["role": "worker", "prompt": "!permission child-attention"])
    hub.submitHuman(call)
    let inq = try Support.waitForPermission(in: hub, title: "child-attention")
    pumpMain(
      until: {
        wc.flushChrome()
        return wc.attentionStore.rows.contains {
          $0.tabId == harnessTab.id && $0.state == "waiting" && $0.inquirySessionId == inq.sessionId
        }
      },
      timeout: Support.timeout, "waiting の Attention 行が立つ")
    let row = try XCTUnwrap(
      wc.attentionStore.rows.first { $0.tabId == harnessTab.id && $0.state == "waiting" })

    // ⌘⌘ Attention パレットを開き、onFocusRow（focusAttentionRow + dismissPalette）を実行する。
    wc.showAttentionPalette()
    XCTAssertEqual(wc.model.overlay, .attentionPalette)
    let palette = try XCTUnwrap(wc.model.attentionPalette)
    palette.onFocusRow?(row)

    // パレット閉鎖後の次 tick（reconfirmFocusNextTick）＋遅延マウントを経ても確認ドックへ着地維持。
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
