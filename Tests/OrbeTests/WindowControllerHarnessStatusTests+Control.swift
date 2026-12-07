import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ハーネスタブの制御 API 投影（`list_tabs.agentState`・`dormantAgentCount`・`start_task` 競合拒否）と
/// 非 `waiting` 状態での `focusAttentionRow` 境界を守る。
extension WindowControllerHarnessStatusTests {
  /// `list_tabs.agentState`（接続済み 4 値・休眠 `null`・`agentSessionId: null`）、
  /// `dormantAgentCount` の休眠ハーネス計上と遷移、および `start_task` のハーネス競合拒否・外部 CLI 解決を守る。
  func testControlListTabsDormantCountAndStartTaskHarnessBusyGate() throws {
    let (localRepo, worktreePath) = try prepareTaskWorktree()
    var global = SettingsLayer()
    global[SettingKeys.defaultAgent] = AgentLaunchOption.harnessCommand
    global[SettingKeys.agentCommandClaude] = "/usr/bin/true"
    let wc = try restoreWorkspaces(
      [
        WorkspaceState(
          name: "main", rootPath: localRepo, activeTab: 0,
          tabs: [
            TabState(cwd: localRepo, agent: nil, explicitTitle: nil),
            .harness(cwd: localRepo, conversationId: UUID()),
          ])
      ],
      global: global)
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

    // 2. 接続済みハーネス（waiting）は list_tabs で "waiting"、start_task は GUI 案内で -32602 拒否。
    let opened = try XCTUnwrap(
      wc.openHarnessTab(workspaceIndex: 0, cwd: worktreePath, selects: true))
    let liveTab = try XCTUnwrap(wc.controlResolveTab(opened.tabId))
    let hub = try attachWorkerHub(to: liveTab, in: wc, workspace: wc.current)
    hub.submitHuman("!permission task-block")
    let inq = try Support.waitForPermission(in: hub, title: "task-block")
    pumpMain(until: { liveTab.agentState == "waiting" }, "waiting 投影")

    let liveTabs = try wc.controlListTabs(workspaceId: wc.current.id).get()
    let liveRow = try XCTUnwrap(liveTabs.first { $0["tabId"] as? Int == liveTab.id })
    XCTAssertEqual(liveRow["agentState"] as? String, "waiting")
    XCTAssertTrue(liveRow["agentSessionId"] is NSNull)

    try verifyStartTaskBusyAndFallback(wc: wc, hub: hub, inquiry: inq, liveTab: liveTab)
  }

  /// 【バグ疑い・xfail】既に `waiting` を離脱したタブへ古い `AttentionRow`（`inquirySessionId` 付き）で
  /// `focusAttentionRow` が呼ばれたとき、非 `waiting` 状態のまま `pendingFocusInquirySessionId` を残留させてはならない。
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

    wc.focusAttentionRow(staleRow)
    XCTExpectFailure(
      "requestFocusInquiry が非 waiting 状態を確認せず pendingFocusInquirySessionId を保存するため残留する"
    ) {
      XCTAssertNil(
        body.pendingFocusInquirySessionId,
        "非 waiting タブへの古い問い合わせジャンプで pendingFocusInquirySessionId が残留してはならない")
    }
  }

  // MARK: - Helpers

  private func prepareTaskWorktree() throws -> (localRepo: String, worktreePath: String) {
    let gitDir = TestScratch.caseDir.appendingPathComponent("task-git")
    try StaleCloneFixture.place(at: gitDir)
    let localRepo = gitDir.appendingPathComponent("web").path
    let worktreePath = gitDir.appendingPathComponent("web-feat-busy").path
    let wtResult = GitRunner.shared.runSync(
      ["worktree", "add", "-b", "feat/busy", worktreePath], cwd: localRepo)
    XCTAssertTrue(wtResult.isSuccess, wtResult.stderrText)
    _ = try stageFakeAgent("claude")
    return (localRepo, worktreePath)
  }

  private func verifyStartTaskBusyAndFallback(
    wc: WindowController,
    hub: HarnessHub,
    inquiry: HarnessInquiry,
    liveTab: WorkspaceTab
  ) throws {
    let task = try wc.taskStore.add(TaskDraft(title: "work", workspace: wc.current.id))
    let busyOutcome = runStartTask(wc, TaskStartRequest(taskId: task.id, branch: "feat/busy"))
    if case .failure(let err) = busyOutcome {
      XCTAssertEqual(err.code, -32602)
      XCTAssertTrue(err.message.contains("operate it in the GUI"), err.message)
    } else {
      XCTFail("待ち中ハーネスタブがある worktree で start_task が通った")
    }
    XCTAssertEqual(wc.taskStore.tasks.first { $0.id == task.id }?.status, .todo, "拒否時はタスク不変")

    try hub.answer(inquiryId: inquiry.id, with: .permission(optionId: "allow"))
    pumpMain(until: { liveTab.agentState == "idle" }, "前面タブの完了消費で idle")
    if case .failure(let err) = runStartTask(
      wc, TaskStartRequest(taskId: task.id, branch: "feat/busy", agent: "harness"))
    {
      XCTAssertEqual(err.code, -32602)
    } else {
      XCTFail("start_task の明示 harness 指定が通った")
    }
    let started = try runStartTask(wc, TaskStartRequest(taskId: task.id, branch: "feat/busy")).get()
    XCTAssertEqual((started["agent"] as? [String: Any])?["command"] as? String, "claude")
  }

  private func runStartTask(_ wc: WindowController, _ request: TaskStartRequest) -> Result<
    [String: Any], ControlError
  > {
    var outcome: Result<Any, ControlError>?
    wc.controlStartTask(request) { outcome = $0 }
    XCTAssertTrue(waitUntil(20) { outcome != nil }, "start_task が答えない")
    switch outcome {
    case .success(let value)?: return .success(value as? [String: Any] ?? [:])
    case .failure(let error)?: return .failure(error)
    case nil: return .failure(ControlError(code: 0, message: "no answer"))
    }
  }
}
