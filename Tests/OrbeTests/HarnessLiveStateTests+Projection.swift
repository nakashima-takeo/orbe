import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `HarnessTabBody` の接続中 `"working"` 投影・`batchProjection`・`attachHub`（`firstInput` 有無）・
/// `detachForClose` 遮断、および `WindowController` 統合（タブバー・TopBar・`list_tabs`・`wait_for_event`・
/// `finalizeHarnessForTermination` 先行終了ガード）を守る。
extension HarnessLiveStateTests {
  /// `HarnessTabBody` の接続開始・連続開始・取消・`attachHub`（`firstInput` あり/なし）・`detachForClose` で
  /// フリッカーや重複 emit や誤 `clear` が起きないことを検証する。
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
    body.beginConnectTask { _ in Task { _ = await gate.wait(resumeOnCancel: true) } }
    XCTAssertEqual(transitions, ["working"])
    let connectingAt = try XCTUnwrap(body.projectedStatus?.stateChangedAt)

    // 連続 beginConnectTask（内部で旧タスク取消）でもフリッカーしない。
    clock = Date(timeIntervalSince1970: 1_500)
    body.beginConnectTask { _ in Task { _ = await gate.wait(resumeOnCancel: true) } }
    XCTAssertEqual(transitions, ["working"], "旧タスク取消＋新タスク開始でフリッカーしない")
    XCTAssertEqual(body.projectedStatus?.stateChangedAt, connectingAt)

    // firstInput ありの attachHub は "working" 継続・stateChangedAt 維持・重複 emit なし。
    body.setPendingFirstInput("!say hi\n!hang")
    clock = Date(timeIntervalSince1970: 2_000)
    body.attachHub(hub)
    XCTAssertEqual(
      transitions, ["working"], "firstInput あり attachHub で working → idle → working フリッカーなし")
    XCTAssertEqual(body.projectedStatus?.stateChangedAt, connectingAt)
    _ = hub.interrupt()
    pumpMain(until: { body.projectedStatus?.state == "idle" }, "interrupt 後の idle 復帰")

    // 別ボディで firstInput なし attachHub: "working" → "idle" へ 1 回で遷移し固着しない。
    let hub2 = try Support.awaitMain {
      try await registry.openNew(Support.makeOptions())
    }
    let body2 = HarnessTabBody(
      conversationId: try XCTUnwrap(UUID(uuidString: hub2.conversationId)),
      cwd: TestScratch.caseDir.path, hostView: HarnessTabHostView(), binding: .fresh())
    var transitions2: [String?] = []
    body2.onProjectionChange = { transitions2.append($0.current?.state) }
    body2.beginConnectTask { _ in Task { _ = await gate.wait(resumeOnCancel: true) } }
    XCTAssertEqual(transitions2, ["working"])
    body2.attachHub(hub2)
    XCTAssertEqual(transitions2, ["working", "idle"], "firstInput なし attachHub で idle へ 1 回遷移")

    // cancelResumeTask による未接続復帰、および detachForClose の誤 emit 遮断。
    let body3 = HarnessTabBody(
      conversationId: UUID(), cwd: TestScratch.caseDir.path, hostView: HarnessTabHostView(),
      binding: .fresh())
    var transitions3: [String?] = []
    body3.onProjectionChange = { transitions3.append($0.current?.state) }
    body3.beginConnectTask { _ in Task { _ = await gate.wait(resumeOnCancel: true) } }
    body3.cancelResumeTask()
    XCTAssertEqual(transitions3, ["working", nil], "接続取消で clear が 1 回出る")
    body3.beginConnectTask { _ in Task { _ = await gate.wait(resumeOnCancel: true) } }
    transitions3.removeAll()
    body3.detachForClose()
    XCTAssertTrue(transitions3.isEmpty, "detachForClose では onProjectionChange を発火しない")
    XCTAssertNil(body3.projectedStatus)
    body2.detachForClose()
  }

  /// 親の再開接続中（`body.isConnecting`）はタブ・TopBar ロールアップ・`list_tabs`・`wait_for_event` が
  /// `"working"` を観測し（通知音なし）、接続失敗で `"clear"` へ戻る。
  func testWindowControllerConnectingProjectsWorkingAcrossSurfacesAndClearsOnFailure() throws {
    let dir = TestScratch.caseDir.path
    let convId = UUID()
    seedSavedConversation(id: convId, cwd: dir)

    let gate = AsyncGate()
    defer { gate.release() }
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "main", rootPath: dir, activeTab: 0,
          tabs: [
            .terminal(cwd: dir),
            .harness(cwd: dir, conversationId: convId),
          ])
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())

    let wc = WindowController(window: OrbeWindowFake()) { _, _, _, _ in
      _ = await gate.wait(resumeOnCancel: true)
      throw HarnessHubError.hubClosed
    }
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
    let clearEvt = try XCTUnwrap(
      (wire.nextResponse()?["result"] as? [String: Any])?["event"] as? [String: Any])
    XCTAssertEqual(clearEvt["value"] as? String, "clear")
  }

  /// `finalizeHarnessForTermination()` 直接呼出時は冒頭の `markTerminating()` 先行と
  /// `handleHarnessProjectionChange` ガードにより、接続中タブの `cancelResumeTask()` で誤 `clear` を emit しない。
  func testFinalizeHarnessForTerminationSuppressesClearEmitWhileConnecting() throws {
    let dir = TestScratch.caseDir.path
    let convId = UUID()
    seedSavedConversation(id: convId, cwd: dir)
    let gate = AsyncGate()
    defer { gate.release() }
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "main", rootPath: dir, activeTab: 0,
          tabs: [.harness(cwd: dir, conversationId: convId)])
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())

    let wc = WindowController(window: OrbeWindowFake()) { _, _, _, _ in
      _ = await gate.wait(resumeOnCancel: true)
      throw CancellationError()
    }
    let tab = try XCTUnwrap(wc.current.tabs.first)
    pumpMain(until: { gate.hasEntered && tab.agentState == "working" }, "接続中 working 到達")

    let wire = ControlWire(target: nil)
    defer { wire.teardown() }
    wire.send([
      "jsonrpc": "2.0", "id": 9, "method": "wait_for_event",
      "params": ["kinds": ["agent_state"], "tabId": tab.id, "timeoutMs": 50],
    ])
    wire.barrier()
    wc.finalizeHarnessForTermination()
    let resp = try XCTUnwrap(wire.nextResponse()?["result"] as? [String: Any])
    XCTAssertEqual(
      resp["timedOut"] as? Bool, true,
      "finalizeHarnessForTermination 冒頭の markTerminating() で clear 誤 emit を抑止する")
    gate.release()
  }

  // MARK: - Helpers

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
