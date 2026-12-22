import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `HarnessTabBody` の接続中 `"working"` 投影・`batchProjection`・`attachHub`（`firstInput` 有無）・
/// `finishConnectTask` 世代保護・`detachForClose` 遮断、および `WindowController` 統合（タブバー・TopBar・
/// Worktree 集約・`list_tabs`・`wait_for_event`・`finalizeHarnessForTermination` 先行終了ガード）を守る。
extension HarnessLiveStateTests {
  /// `HarnessTabBody` の接続開始・連続開始・`finishConnectTask` トークン保護・`attachHub`（`firstInput` あり/なし）・
  /// 失敗/取消復帰・`detachForClose` でフリッカーや重複 emit や誤 `clear` が起きないことを検証する。
  func testTabBodyConnectingProjectionBatchingAttachHubAndDetachGuard() throws {
    let convId = UUID()
    let registry = HarnessHubRegistry()
    defer { Support.shutdownAll(registry) }
    let hub = try Support.awaitMain {
      try await registry.openNew(Support.makeOptions(conversationId: convId.uuidString))
    }

    var clock = Date(timeIntervalSince1970: 1_000)
    let body = HarnessTabBody(
      conversationId: convId, cwd: TestScratch.caseDir.path, hostView: HarnessTabHostView(),
      binding: .fresh())
    defer { body.detachForClose() }
    body.now = { clock }

    var transitions: [String?] = []
    body.onProjectionChange = { change in
      transitions.append(change.current?.state)
    }

    let gate = AsyncGate()
    defer { gate.release() }
    var staleToken: UInt64 = 0
    var activeToken: UInt64 = 0
    body.beginConnectTask { token in
      staleToken = token
      return Task { _ = await gate.wait(resumeOnCancel: true) }
    }
    XCTAssertEqual(transitions, ["working"])
    let connectingAt = try XCTUnwrap(body.projectedStatus?.stateChangedAt)

    // 連続 beginConnectTask（内部で旧タスク取消）でもフリッカーせず、旧トークン終了は無視する。
    clock = Date(timeIntervalSince1970: 1_500)
    body.beginConnectTask { token in
      activeToken = token
      return Task { _ = await gate.wait(resumeOnCancel: true) }
    }
    body.finishConnectTask(token: staleToken)
    XCTAssertEqual(transitions, ["working"], "旧タスク取消＋新タスク開始・旧トークン終了でフリッカーしない")
    XCTAssertEqual(body.projectedStatus?.stateChangedAt, connectingAt)

    // firstInput ありの attachHub は "working" 継続・stateChangedAt 維持・遅延 finishConnectTask も no-op。
    body.setPendingFirstInput(.composer("!say hi\n!hang"))
    clock = Date(timeIntervalSince1970: 2_000)
    body.attachHub(hub)
    body.finishConnectTask(token: activeToken)
    XCTAssertEqual(
      transitions, ["working"], "firstInput あり attachHub と後続 finishConnectTask でフリッカーなし")
    XCTAssertEqual(body.projectedStatus?.stateChangedAt, connectingAt)
    _ = hub.interrupt()
    pumpMain(until: { body.projectedStatus?.state == "idle" }, "interrupt 後の idle 復帰")

    try verifySavedAttachFailureCancelAndDetachGuard(registry: registry, gate: gate)
  }

  /// 親の再開接続中（`body.isConnecting`）はタブ・TopBar ロールアップ・Worktree 集約・`list_tabs`・
  /// `wait_for_event` が `"working"` を観測し（通知音なし）、接続失敗で `"clear"` へ戻る。
  /// （対: `testFinalizeHarnessForTerminationSuppressesClearEmitWhileConnecting` の否定条件は、
  /// ここで失敗時 `clear` が制御キューへ同期配送されて届くことを前提とする）
  func testWindowControllerConnectingProjectsWorkingAcrossSurfacesAndClearsOnFailure() throws {
    let dir = TestScratch.caseDir.path
    let gate = AsyncGate()
    defer { gate.release() }
    let wc = try makeGatedResumeWindowController(
      dir: dir, includeLeadingTerminal: true, gate: gate, errorToThrow: HarnessHubError.hubClosed)
    defer {
      wc.finalizeHarnessForTermination()
      gate.release()
    }

    let harnessTab = wc.current.tabs[1]
    let sound = try XCTUnwrap(wc.soundPlayer as? SoundPlayerFake)
    let soundsBefore = sound.played.count
    let wire = ControlWire(target: nil)
    defer { wire.teardown() }
    wire.send([
      "jsonrpc": "2.0", "id": 1, "method": "wait_for_event",
      "params": ["kinds": ["agent_state"], "tabId": harnessTab.id, "value": "working"],
    ])
    wire.send([
      "jsonrpc": "2.0", "id": 2, "method": "wait_for_event",
      "params": ["kinds": ["agent_state"], "tabId": harnessTab.id, "value": "clear"],
    ])
    wire.barrier()

    wc.select(.tab(harnessTab))
    pumpMain(
      until: { gate.hasEntered && harnessTab.harnessBody?.isConnecting == true },
      "再開接続中へ到達")
    wc.flushChrome()

    XCTAssertEqual(harnessTab.agentState, "working", "接続中ハーネスタブは working を投影する")
    XCTAssertEqual(AgentRollup.grandTotal(of: wc.workspaces)["working"], 1, "TopBar ロールアップへ計上される")
    XCTAssertEqual(wc.worktreeAgents.agents[dir]?.state, .working, "Worktree 集約も接続中 working を反映する")
    let listed = try wc.controlListTabs(workspaceId: wc.current.id).get()
    let row = try XCTUnwrap(listed.first { $0["tabId"] as? Int == harnessTab.id })
    XCTAssertEqual(row["agentState"] as? String, "working", "list_tabs も接続中 working を返す")
    XCTAssertEqual(sound.played.count, soundsBefore, "接続中投影では通知音を鳴らさない")
    let workingEvt = try XCTUnwrap(
      (wire.nextResponse()?["result"] as? [String: Any])?["event"] as? [String: Any])
    XCTAssertEqual(workingEvt["value"] as? String, "working")

    // 接続失敗で nil（clear）へ戻る。
    gate.release()
    pumpMain(until: { harnessTab.agentState == nil }, "接続失敗後に投影が消去される")
    wc.flushChrome()
    XCTAssertNil(wc.worktreeAgents.agents[dir], "接続失敗後は Worktree 集約からも消える")
    let clearEvt = try XCTUnwrap(
      (wire.nextResponse()?["result"] as? [String: Any])?["event"] as? [String: Any],
      "接続失敗時は agent_state: clear が制御キューへ同期配送される（これが成り立たなくなれば "
        + "testFinalizeHarnessForTerminationSuppressesClearEmitWhileConnecting の barrier 判定も成り立たない）"
    )
    XCTAssertEqual(clearEvt["value"] as? String, "clear")
  }

  /// `finalizeHarnessForTermination()` 直接呼出時は冒頭の `markTerminating()` 先行と
  /// `handleHarnessProjectionChange` ガードにより、接続中タブの `cancelResumeTask()` で誤 `clear` を emit しない。
  /// 否定条件はタイムアウト待機せず、制御キュー順序に基づく `wire.barrier()` で決定論的に検証する。
  func testFinalizeHarnessForTerminationSuppressesClearEmitWhileConnecting() throws {
    let dir = TestScratch.caseDir.path
    let gate = AsyncGate()
    defer { gate.release() }
    let wc = try makeGatedResumeWindowController(
      dir: dir, includeLeadingTerminal: false, gate: gate, errorToThrow: CancellationError())
    let tab = try XCTUnwrap(wc.current.tabs.first)
    pumpMain(until: { gate.hasEntered && tab.agentState == "working" }, "接続中 working 到達")

    let wire = ControlWire(target: nil)
    defer { wire.teardown() }
    wire.send([
      "jsonrpc": "2.0", "id": 9, "method": "wait_for_event",
      "params": ["kinds": ["agent_state"], "tabId": tab.id],
    ])
    wire.barrier()

    wc.finalizeHarnessForTermination()
    XCTAssertNil(tab.agentState, "前提: cancelResumeTask によりタブ投影自体は消去される")
    // emit が起きていれば制御キュー上で barrier より先に待機応答が届き barrier が失敗する。
    wire.barrier()
    gate.release()
  }

  // MARK: - Helpers

  private func makeGatedResumeWindowController(
    dir: String,
    includeLeadingTerminal: Bool,
    gate: AsyncGate,
    errorToThrow: Error
  ) throws -> WindowController {
    let convId = UUID()
    seedSavedConversation(id: convId, cwd: dir)
    var tabs: [TabState] = []
    if includeLeadingTerminal { tabs.append(.terminal(cwd: dir)) }
    tabs.append(.harness(cwd: dir, conversationId: convId))
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [WorkspaceState(name: "main", rootPath: dir, activeTab: 0, tabs: tabs)])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    return WindowController(window: OrbeWindowFake()) { _, _, _, _ in
      _ = await gate.wait(resumeOnCancel: true)
      throw errorToThrow
    }
  }

  private func verifySavedAttachFailureCancelAndDetachGuard(
    registry: HarnessHubRegistry,
    gate: AsyncGate
  ) throws {
    let dir = TestScratch.caseDir.path
    // .saved 結合での接続中投影 → firstInput なし attachHub（1 回 idle 遷移）→ 遅延 finishConnectTask no-op。
    let hub2 = try Support.awaitMain {
      try await registry.openNew(Support.makeOptions())
    }
    let convId2 = try XCTUnwrap(UUID(uuidString: hub2.conversationId))
    let stamp = Date(timeIntervalSince1970: 1_760_000_000)
    let saved = HarnessSavedConversation(
      id: convId2.uuidString, cwd: dir, workspaceId: Support.defaultWorkspaceId,
      workspaceRootPath: dir, title: "再開", createdAt: stamp, updatedAt: stamp, closure: nil,
      sessions: [])
    let body2 = HarnessTabBody(
      conversationId: convId2, cwd: dir, hostView: HarnessTabHostView(),
      binding: .saved(saved, failure: nil))
    defer { body2.detachForClose() }
    var transitions2: [String?] = []
    body2.onProjectionChange = { transitions2.append($0.current?.state) }
    var savedToken: UInt64 = 0
    body2.beginConnectTask { token in
      savedToken = token
      return Task { _ = await gate.wait(resumeOnCancel: true) }
    }
    XCTAssertEqual(transitions2, ["working"], ".saved 接続試行中も working を投影する")
    body2.attachHub(hub2)
    body2.finishConnectTask(token: savedToken)
    XCTAssertEqual(transitions2, ["working", "idle"], "firstInput なし attachHub で idle へ 1 回遷移")

    // 失敗後の finishConnectTask、cancelResumeTask、および detachForClose の誤 emit 遮断。
    let body3 = HarnessTabBody(
      conversationId: UUID(), cwd: dir, hostView: HarnessTabHostView(), binding: .fresh())
    var transitions3: [String?] = []
    body3.onProjectionChange = { transitions3.append($0.current?.state) }
    var failToken: UInt64 = 0
    body3.beginConnectTask { token in
      failToken = token
      return Task { _ = await gate.wait(resumeOnCancel: true) }
    }
    body3.binding = .fresh(failure: .other("connect failed"))
    body3.finishConnectTask(token: failToken)
    XCTAssertEqual(transitions3, ["working", nil], "接続失敗後の finishConnectTask で clear が 1 回出る")

    transitions3.removeAll()
    body3.beginConnectTask { _ in Task { _ = await gate.wait(resumeOnCancel: true) } }
    body3.cancelResumeTask()
    XCTAssertEqual(transitions3, ["working", nil], "接続取消で clear が 1 回出る")

    body3.beginConnectTask { _ in Task { _ = await gate.wait(resumeOnCancel: true) } }
    transitions3.removeAll()
    body3.detachForClose()
    XCTAssertTrue(transitions3.isEmpty, "detachForClose では onProjectionChange を発火しない")
    XCTAssertNil(body3.projectedStatus)
  }

  private func seedSavedConversation(id: UUID, cwd: String) {
    let stamp = Date(timeIntervalSince1970: 1_760_000_000)
    let store = HarnessConversationStore.open(pruneOnOpen: false)
    defer { store.close() }
    XCTAssertTrue(
      store.syncConversation(
        .init(
          conversationId: id.uuidString, cwd: cwd, workspaceId: Support.defaultWorkspaceId,
          workspaceRootPath: cwd, title: "再開", createdAt: stamp, updatedAt: stamp,
          clearClosure: false,
          sessions: [
            .init(
              id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
              model: "fake-small", agentSessionId: "a1", startSeq: 0, newEntries: [])
          ])))
  }
}
