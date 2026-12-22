import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ハーネスタブの制御 API 投影（`list_tabs.agentState`・`dormantAgentCount`）と
/// 非 `waiting` 状態での `focusAttentionRow` 境界を守る。
extension WindowControllerHarnessStatusTests {
  /// `list_tabs.agentState`（接続済み 4 値・休眠 `null`・`agentSessionId: null`）と、
  /// `dormantAgentCount` の休眠ハーネス計上と遷移を守る。
  func testControlListTabsAndDormantCountProjectHarnessState() throws {
    let wc = try restoreWorkspaces([
      WorkspaceState(
        name: "main", rootPath: repo.root, activeTab: 0,
        tabs: [
          TabState(cwd: repo.root, agent: nil, explicitTitle: nil),
          .harness(cwd: repo.root, conversationId: UUID()),
        ])
    ])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    // 1. 休眠ハーネスタブは dormantAgentCount に計上され、list_tabs の agentState は null。
    let dormantTab = wc.current.tabs[1]
    XCTAssertEqual(wc.current.dormantAgentCount(), 1, "休眠ハーネスタブを計上する")
    let beforeTabs = try wc.controlListTabs(workspaceId: wc.current.id).get()
    let dormantRow = try XCTUnwrap(beforeTabs.first { $0["tabId"] as? Int == dormantTab.id })
    XCTAssertTrue(dormantRow["agentState"] is NSNull)
    XCTAssertTrue(dormantRow["agentSessionId"] is NSNull)
    wc.select(.tab(dormantTab))
    XCTAssertEqual(wc.current.dormantAgentCount(), 0, "選択で materialize すると休眠計上から外れる")

    // 2. 接続済みハーネス（waiting）は list_tabs で "waiting"。
    let opened = try XCTUnwrap(wc.openHarnessTab(workspaceIndex: 0, cwd: repo.root, selects: true))
    let liveTab = try XCTUnwrap(wc.controlResolveTab(opened.tabId))
    let hub = try attachWorkerHub(to: liveTab, in: wc, workspace: wc.current)
    hub.submitHuman("!permission control-list")
    _ = try Support.waitForPermission(in: hub, title: "control-list")
    pumpMain(until: { liveTab.agentState == "waiting" }, "waiting 投影")

    let liveTabs = try wc.controlListTabs(workspaceId: wc.current.id).get()
    let liveRow = try XCTUnwrap(liveTabs.first { $0["tabId"] as? Int == liveTab.id })
    XCTAssertEqual(liveRow["agentState"] as? String, "waiting")
    XCTAssertTrue(liveRow["agentSessionId"] is NSNull)
  }

  /// 既に `waiting` を離脱したタブへ古い `AttentionRow`（`inquirySessionId` 付き）で
  /// `focusAttentionRow` が呼ばれたとき、非 `waiting` 状態のまま `pendingFocusInquirySessionId` を残留させない。
  func testFocusAttentionRowOnNonWaitingTabDoesNotLeaveStalePendingInquiry() throws {
    let wc = try restoreWorkspaces([
      WorkspaceState(
        name: "main", rootPath: repo.root, activeTab: 0,
        tabs: [TabState(cwd: repo.root, agent: nil, explicitTitle: nil)])
    ])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let opened = try XCTUnwrap(wc.openHarnessTab(workspaceIndex: 0, cwd: repo.root, selects: true))
    let harnessTab = try XCTUnwrap(wc.controlResolveTab(opened.tabId))
    let body = try XCTUnwrap(harnessTab.harnessBody)
    let hub = try attachWorkerHub(to: harnessTab, in: wc, workspace: wc.current)

    hub.submitHuman("!permission stale-click")
    let inq = try Support.waitForPermission(in: hub, title: "stale-click")
    pumpMain(until: { harnessTab.agentState == "waiting" }, "waiting 到達")
    wc.flushChrome()
    let staleRow = try XCTUnwrap(wc.attentionStore.rows.first)

    // 問い合わせ解消後に古い AttentionRow（メニューバー②ピルなど）からフォーカスされる。
    try hub.answer(inquiryId: inq.id, with: .permission(optionId: "allow"))
    pumpMain(until: { harnessTab.agentState == "idle" }, "idle 復帰")

    let streamModel = try XCTUnwrap(body.hostView.streamModel)
    let tokenBefore = streamModel.inquiryFocusRequest
    wc.focusAttentionRow(staleRow)
    XCTAssertNil(
      body.pendingFocusInquirySessionId,
      "非 waiting タブへの古い問い合わせジャンプで pendingFocusInquirySessionId が残留してはならない")
    XCTAssertEqual(
      streamModel.inquiryFocusRequest, tokenBefore,
      "非 waiting タブへの古い問い合わせジャンプでフォーカストークンが誤発行されない")
  }

  /// 複数問い合わせの `waiting → waiting` 繰り上がり時に、`requestFocusInquiry(preferredSessionId:)` の
  /// 非先頭一致・解消済み先頭フォールバック・閉鎖済みタブ拒否を検証する。
  func testWaitingRolloverFocusMatchesNonHeadFallsBackToHeadAndRejectsClosed() throws {
    let wc = try restoreWorkspaces([
      WorkspaceState(
        name: "main", rootPath: repo.root, activeTab: 0,
        tabs: [TabState(cwd: repo.root, agent: nil, explicitTitle: nil)])
    ])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let opened = try XCTUnwrap(wc.openHarnessTab(workspaceIndex: 0, cwd: repo.root, selects: true))
    let harnessTab = try XCTUnwrap(wc.controlResolveTab(opened.tabId))
    let body = try XCTUnwrap(harnessTab.harnessBody)
    let hub = try attachWorkerHub(to: harnessTab, in: wc, workspace: wc.current)

    let c1 = try Support.toolLine("Agent", ["role": "worker", "prompt": "!permission roll-one"])
    let c2 = try Support.toolLine("Agent", ["role": "worker", "prompt": "!permission roll-two"])
    hub.submitHuman("\(c1)\n\(c2)")
    _ = try Support.waitForPermission(in: hub, title: "roll-one")
    _ = try Support.waitForPermission(in: hub, title: "roll-two")
    pumpMain(until: { body.projectedStatus?.inquiryCount == 2 }, "2 件の問い合わせが揃う")
    wc.flushChrome()

    let staleRow = try XCTUnwrap(wc.attentionStore.rows.first)
    let headSessionId = try XCTUnwrap(staleRow.inquirySessionId)
    let headInquiry = try XCTUnwrap(hub.inquiries.first { $0.sessionId == headSessionId })
    let nextInquiry = try XCTUnwrap(hub.inquiries.first { $0.sessionId != headSessionId })

    let streamModel = try XCTUnwrap(body.hostView.streamModel)

    // 2 件待ち中に非先頭の問い合わせ ID を指定した場合は先頭へ潰さず一致セッションへ切り替わる。
    body.requestFocusInquiry(preferredSessionId: nextInquiry.sessionId)
    XCTAssertEqual(streamModel.activeDisplayedSessionId, nextInquiry.sessionId)
    XCTAssertEqual(streamModel.inquiryFocusRequest?.sessionId, nextInquiry.sessionId)
    wc.focusAttentionRow(staleRow)
    XCTAssertEqual(streamModel.activeDisplayedSessionId, headSessionId)
    XCTAssertEqual(streamModel.inquiryFocusRequest?.sessionId, headSessionId)

    // 先頭問い合わせを回答して waiting → waiting 繰り上がり。
    try hub.answer(inquiryId: headInquiry.id, with: .permission(optionId: "allow"))
    pumpMain(
      until: {
        body.projectedStatus?.state == "waiting"
          && body.projectedStatus?.inquirySessionId == nextInquiry.sessionId
      },
      "先頭解消で次問い合わせへ繰り上がり")

    // 解消済み行は最新先頭へフォールバックし、閉鎖済みタブでは保留もトークン発行も行わない。
    wc.focusAttentionRow(staleRow)
    XCTAssertEqual(streamModel.activeDisplayedSessionId, nextInquiry.sessionId)
    let tokenBeforeClose = try XCTUnwrap(streamModel.inquiryFocusRequest)
    XCTAssertEqual(tokenBeforeClose.sessionId, nextInquiry.sessionId)
    wc.closeTab(harnessTab, origin: .controlAPI)
    XCTAssertNil(body.onFocusInquiry, "閉鎖後は onFocusInquiry が解除される")
    body.requestFocusInquiry(preferredSessionId: nextInquiry.sessionId)
    XCTAssertNil(body.pendingFocusInquirySessionId, "閉鎖済みタブでは保留を残さない")
    XCTAssertEqual(streamModel.inquiryFocusRequest, tokenBeforeClose, "閉鎖済みタブではトークンを再発行しない")
  }
}
