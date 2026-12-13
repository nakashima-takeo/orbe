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
  /// 非先頭一致・解消済み先頭フォールバック・閉鎖済みタブ拒否と `pendingFocusInquirySessionId` 掃除を検証する。
  func testWaitingRolloverClearsResolvedPendingInquiryAndFocusFallsBackToHead() throws {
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
    XCTAssertNil(body.pendingFocusInquirySessionId)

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

  /// `start_task` の `busyAgentTab` は未投影起動中（`isConnecting` 単独・`isStarting` 単独）を
  /// 固定 `"working"` で `-32602` 拒否し、膠着済み（`"done"` / `"idle"`）ハーネスタブは許可する。
  func testStartTaskRejectsConnectingOrStartingHarnessAndAllowsDeadlockedHarness() throws {
    let (localRepo, worktreePath) = try prepareTaskWorktree()
    try verifyStartTaskRejectsConnectingOnly(localRepo: localRepo, worktreePath: worktreePath)
    try verifyStartTaskRejectsStartingOnlyAndAllowsDeadlocked(
      localRepo: localRepo, worktreePath: worktreePath)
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

  private func verifyStartTaskRejectsConnectingOnly(localRepo: String, worktreePath: String) throws
  {
    let convId = UUID()
    let now = Date(timeIntervalSince1970: 1_760_000_000)
    do {
      let store = HarnessConversationStore.open(pruneOnOpen: false)
      defer { store.close() }
      XCTAssertTrue(
        store.syncConversation(
          .init(
            conversationId: convId.uuidString, cwd: worktreePath, workspaceId: UUID(),
            workspaceRootPath: localRepo, title: "待機", createdAt: now, updatedAt: now,
            clearClosure: false,
            sessions: [
              .init(
                id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
                model: "fake-small", agentSessionId: "a1", startSeq: 0, newEntries: [])
            ])))
    }
    let gate = AsyncGate()
    defer { gate.release() }
    var global = SettingsLayer()
    global[SettingKeys.agentCommandClaude] = "/usr/bin/true"
    SettingsPersistence.saveGlobal(global)
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "main", rootPath: localRepo, activeTab: 0,
          tabs: [.harness(cwd: worktreePath, conversationId: convId)])
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    try autoreleasepool {
      let wc = WindowController(window: OrbeWindowFake()) { _, _, _, _ in
        _ = await gate.wait(resumeOnCancel: true)
        throw CancellationError()
      }
      defer {
        wc.finalizeHarnessForTermination()
        gate.release()
      }

      let tab = try XCTUnwrap(wc.current.tabs.first)
      let body = try XCTUnwrap(tab.harnessBody)
      pumpMain(until: { gate.hasEntered && body.isConnecting }, "isConnecting 単独待機中へ到達")
      XCTAssertNil(tab.agentState)
      XCTAssertFalse(wc.harnessHubRegistry.isStarting(conversationId: convId.uuidString))

      let task = try wc.taskStore.add(TaskDraft(title: "connect-busy", workspace: wc.current.id))
      assertStartTaskWorkingReject(wc: wc, taskId: task.id, branch: "feat/busy")
    }
    nextTurn()
  }

  private func verifyStartTaskRejectsStartingOnlyAndAllowsDeadlocked(
    localRepo: String, worktreePath: String
  ) throws {
    let dir = TestScratch.caseDir
    let holdInit = dir.appendingPathComponent("start-task-hold").path
    let termFlag = dir.appendingPathComponent("start-task-term").path
    let allowExit = dir.appendingPathComponent("start-task-allow").path
    let gated = try HarnessEngineTests.makeTimedGatedACPScript(
      named: "start_task_starting.py", termFlag: termFlag, allowExit: allowExit,
      holdInitializeUntil: holdInit)
    var global = SettingsLayer()
    global[SettingKeys.agentCommandClaude] = "/usr/bin/true"
    let wc = try restoreWorkspaces(
      [
        WorkspaceState(
          name: "main", rootPath: localRepo, activeTab: 0,
          tabs: [TabState(cwd: localRepo, agent: nil, explicitTitle: nil)])
      ],
      global: global)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    defer {
      FileManager.default.createFile(atPath: holdInit, contents: Data())
      FileManager.default.createFile(atPath: allowExit, contents: Data())
    }

    // 1. body.isConnecting == false かつ registry.isStarting == true → 固定 "working" で拒否。
    let openedStart = try XCTUnwrap(
      wc.openHarnessTab(workspaceIndex: 0, cwd: worktreePath, selects: false))
    let startTab = try XCTUnwrap(wc.controlResolveTab(openedStart.tabId))
    let startBody = try XCTUnwrap(startTab.harnessBody)
    let openTask = Task { @MainActor in
      _ = try? await wc.harnessHubRegistry.openNew(
        Support.makeOptions(
          conversationId: startBody.conversationId.uuidString, cwd: worktreePath,
          workspaceId: wc.current.id, workspaceRootPath: localRepo,
          launcher: { _ in
            .init(executable: gated, arguments: [], environment: ["PATH": "/usr/bin:/bin"])
          }))
    }
    defer { openTask.cancel() }
    pumpMain(
      until: {
        wc.harnessHubRegistry.isStarting(conversationId: startBody.conversationId.uuidString)
      },
      "registry.isStarting 到達")
    XCTAssertFalse(startBody.isConnecting)
    XCTAssertNil(startTab.agentState)

    let busyTask = try wc.taskStore.add(TaskDraft(title: "starting-busy", workspace: wc.current.id))
    assertStartTaskWorkingReject(wc: wc, taskId: busyTask.id, branch: "feat/busy")
    wc.closeTab(startTab, origin: .controlAPI)
    FileManager.default.createFile(atPath: holdInit, contents: Data())
    FileManager.default.createFile(atPath: allowExit, contents: Data())
    pumpMain(until: { !wc.hasAnyLiveHarnessEntries }, "starting タブ回収")

    // 2. AskParent 相互待ち膠着（未読 "done" と既読 "idle" の双方）は非競合として許可する。
    try verifyDeadlockedHarnessAllowsStartTask(wc: wc, worktreePath: worktreePath)
  }

  private func verifyDeadlockedHarnessAllowsStartTask(
    wc: WindowController, worktreePath: String
  ) throws {
    let opened = try XCTUnwrap(
      wc.openHarnessTab(workspaceIndex: 0, cwd: worktreePath, selects: true))
    let deadlockedTab = try XCTUnwrap(wc.controlResolveTab(opened.tabId))
    let hub = try attachWorkerHub(to: deadlockedTab, in: wc, workspace: wc.current)
    wc.select(.tab(wc.current.tabs[0]))

    let askParent = try Support.toolLine("AskParent", ["question": "deadlock-start-task"])
    hub.submitHuman(try Support.toolLine("Agent", ["role": "worker", "prompt": askParent]))
    pumpMain(
      until: { !hub.deadlockedChildIds.isEmpty && deadlockedTab.agentState == "done" },
      "未読膠着 done 到達")
    XCTAssertTrue(wc.hasActiveOrWaitingHarnessWork(deadlockedTab), "前提: 子 .waitingParent 残存")

    let t1 = try wc.taskStore.add(TaskDraft(title: "deadlock-done", workspace: wc.current.id))
    let res1 = try runStartTask(wc, TaskStartRequest(taskId: t1.id, branch: "feat/busy")).get()
    if let newTabId = res1["tabId"] as? Int, let spawned = wc.controlResolveTab(newTabId) {
      wc.closeTab(spawned, origin: .controlAPI)
    }
    try wc.taskStore.delete(t1.id)

    wc.select(.tab(deadlockedTab))
    pumpMain(until: { deadlockedTab.agentState == "idle" }, "既読膠着 idle 到達")
    XCTAssertTrue(wc.hasActiveOrWaitingHarnessWork(deadlockedTab), "前提: 既読膠着も子 .waitingParent 残存")

    let t2 = try wc.taskStore.add(TaskDraft(title: "deadlock-idle", workspace: wc.current.id))
    let res2 = try runStartTask(wc, TaskStartRequest(taskId: t2.id, branch: "feat/busy")).get()
    XCTAssertEqual((res2["agent"] as? [String: Any])?["command"] as? String, "claude")
  }

  private func assertStartTaskWorkingReject(
    wc: WindowController, taskId: Int, branch: String,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    let outcome = runStartTask(wc, TaskStartRequest(taskId: taskId, branch: branch))
    if case .failure(let err) = outcome {
      XCTAssertEqual(err.code, -32602, file: file, line: line)
      XCTAssertTrue(
        err.message.contains("a harness agent is working"), err.message, file: file, line: line)
      XCTAssertTrue(
        err.message.contains("operate it in the GUI"), err.message, file: file, line: line)
    } else {
      XCTFail("未接続起動中ハーネスタブがある worktree で start_task が通った", file: file, line: line)
    }
    XCTAssertEqual(
      wc.taskStore.tasks.first { $0.id == taskId }?.status, .todo,
      "拒否時はタスク状態を変更しない", file: file, line: line)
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
