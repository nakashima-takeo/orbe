import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessLiveStateTests {
  func testClearingAnUnreadFailureAfterRecoveryLeavesTheDraftUntouched() throws {
    let body = HarnessTabBody(
      conversationId: UUID(), cwd: TestScratch.caseDir.path, binding: .fresh())
    defer { body.detachForClose() }
    var changes: [String] = []
    body.onChange = { change in
      if case .bodyChanged = change { changes.append("body") }
    }
    body.onEvent = { event in
      if case .agentState(let status, _) = event { changes.append(status?.state ?? "clear") }
    }
    body.failFreshConnectImmediately(
      draft: .init(), environment: .empty, failure: .adapterNotInstalled(nil),
      pendingFirstInput: .composer("最初の依頼"))
    XCTAssertEqual(changes, ["body", "done"])
    let failedAt = try XCTUnwrap(body.connectFailureStateChangedAt)

    changes.removeAll()
    body.updateDraftEnvironment(.empty) { _, _ in nil }
    XCTAssertTrue(body.hasUnreadConnectFailure)
    XCTAssertEqual(body.connectFailureStateChangedAt, failedAt)
    body.updateFreshDraft { $0.selectApprovalPolicy(.never) }
    XCTAssertEqual(changes, ["body", "body"])
    XCTAssertEqual(body.connectFailureStateChangedAt, failedAt)

    changes.removeAll()
    body.clearConnectFailure()
    XCTAssertEqual(changes, ["clear"])
    XCTAssertNil(body.connectFailureStateChangedAt)
    XCTAssertEqual(body.stash.items.map(\.text), ["最初の依頼"])
  }

  func testRepeatedImmediateConnectFailureWhileUnreadUpdatesTimestampAndRenotifiesWithoutClear() {
    var clock = Date(timeIntervalSince1970: 1_000)
    let body = HarnessTabBody(
      conversationId: UUID(), cwd: TestScratch.caseDir.path, binding: .fresh())
    defer { body.detachForClose() }
    body.now = { clock }

    var agentStates: [(state: String?, at: Date?)] = []
    var agentChangedCount = 0
    var needsAttentionCount = 0
    body.onEvent = { event in
      switch event {
      case .agentState(let status, _):
        agentStates.append((status?.state, status?.stateChangedAt))
      case .agentChanged:
        agentChangedCount += 1
      case .needsAttention:
        needsAttentionCount += 1
      default:
        break
      }
    }

    func failAndAssert(at date: Date, failure: HarnessConnectFailure, line: UInt = #line) {
      agentStates.removeAll()
      agentChangedCount = 0
      needsAttentionCount = 0
      clock = date
      body.failFreshConnectImmediately(
        draft: .init(), environment: .empty, failure: failure,
        pendingFirstInput: .composer("最初の依頼"))
      XCTAssertEqual(agentStates.count, 1, line: line)
      XCTAssertEqual(agentStates.first?.state, "done", line: line)
      XCTAssertEqual(agentStates.first?.at, date, line: line)
      XCTAssertEqual(agentChangedCount, 1, line: line)
      XCTAssertEqual(needsAttentionCount, 1, line: line)
      XCTAssertEqual(body.connectFailureStateChangedAt, date, line: line)
      XCTAssertEqual(body.projectedStatus?.stateChangedAt, date, line: line)
    }

    failAndAssert(at: Date(timeIntervalSince1970: 1_000), failure: .adapterNotInstalled(.claude))
    failAndAssert(at: Date(timeIntervalSince1970: 1_200), failure: .other("再同期失敗"))
    failAndAssert(at: Date(timeIntervalSince1970: 1_200), failure: .other("固定時計での再失敗"))

    agentStates.removeAll()
    agentChangedCount = 0
    needsAttentionCount = 0
    body.recomputeProjection()
    XCTAssertTrue(agentStates.isEmpty)
    XCTAssertEqual(agentChangedCount, 0)
    XCTAssertEqual(needsAttentionCount, 0)
  }

  func testBatchProjectionEmitsDeferredAgentChangedWhenRootKindChangesWithoutProjectionChange() {
    let body = HarnessTabBody(
      conversationId: UUID(), cwd: TestScratch.caseDir.path,
      binding: .fresh(draft: HarnessDraftConfig(kind: .claude)))
    defer { body.detachForClose() }

    var events: [String] = []
    var snapshots: [(kind: HarnessAgentKind?, state: String?)] = []
    body.onEvent = { [unowned body] event in
      switch event {
      case .agentState(let status, _):
        events.append("state:\(status?.state ?? "clear")")
      case .agentChanged:
        events.append("agentChanged")
        snapshots.append((body.rootKind, body.projectedStatus?.state))
      case .connectionChanged:
        events.append("connectionChanged")
      default:
        break
      }
    }

    body.updateFreshDraft { $0.select(kind: .codex, model: nil) }
    XCTAssertEqual(events, ["agentChanged", "connectionChanged"])
    XCTAssertEqual(snapshots.map(\.kind), [.codex])
    XCTAssertEqual(snapshots.map(\.state), [nil])

    let gate = AsyncGate()
    defer { gate.release() }
    body.beginConnectTask(
      connectingTarget: HarnessConnectTarget(kind: .codex, model: nil)
    ) { _ in Task { _ = await gate.wait(resumeOnCancel: true) } }
    XCTAssertEqual(body.projectedStatus?.state, "working")

    events.removeAll()
    snapshots.removeAll()
    body.beginConnectTask(
      connectingTarget: HarnessConnectTarget(kind: .claude, model: nil)
    ) { _ in Task { _ = await gate.wait(resumeOnCancel: true) } }
    XCTAssertEqual(events, ["agentChanged", "connectionChanged"])
    XCTAssertEqual(snapshots.map(\.kind), [.claude])
    XCTAssertEqual(snapshots.map(\.state), ["working"])
  }

  func testAnImmediateFailureWithoutInputDoesNotRecoverOrAnnounceAnEarlierInput() {
    let body = HarnessTabBody(
      conversationId: UUID(), cwd: TestScratch.caseDir.path, binding: .fresh())
    defer { body.detachForClose() }
    var states: [String] = []
    body.onEvent = { event in
      if case .agentState(let status, _) = event { states.append(status?.state ?? "clear") }
    }
    body.beginConnectTask(pendingFirstInput: .composer("前の依頼")) { _ in Task {} }
    body.failFreshConnectImmediately(
      draft: .init(), environment: .empty, failure: .adapterNotInstalled(nil))
    XCTAssertEqual(states, ["working", "clear"])
    XCTAssertTrue(body.stash.items.isEmpty)
  }

  func testTabBodyConnectingProjectionBatchingAttachHubAndDetachGuard() throws {
    let convId = UUID()
    let registry = HarnessHubRegistry()
    defer { Support.shutdownAll(registry) }
    let hub = try Support.awaitMain {
      try await registry.openNew(Support.makeOptions(conversationId: convId.uuidString))
    }

    var clock = Date(timeIntervalSince1970: 1_000)
    let body = HarnessTabBody(
      conversationId: convId, cwd: TestScratch.caseDir.path,
      binding: .fresh(draft: HarnessDraftConfig(kind: .claude)))
    defer { body.detachForClose() }
    body.now = { clock }

    var transitions: [String?] = []
    body.onEvent = { [unowned body] event in
      if case .agentChanged = event { transitions.append(body.projectedStatus?.state) }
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

    clock = Date(timeIntervalSince1970: 1_500)
    body.beginConnectTask { token in
      activeToken = token
      return Task { _ = await gate.wait(resumeOnCancel: true) }
    }
    body.finishConnectTask(token: staleToken)
    XCTAssertEqual(transitions, ["working"], "旧タスク取消＋新タスク開始・旧トークン終了でフリッカーしない")
    XCTAssertEqual(body.projectedStatus?.stateChangedAt, connectingAt)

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

  func testWindowControllerConnectingProjectsWorkingAcrossSurfacesAndClearsOnFailure() throws {
    let dir = TestScratch.caseDir.path
    let gate = AsyncGate()
    defer { gate.release() }
    let wc = try makeGatedResumeWindowController(
      dir: dir, includeLeadingTerminal: true, gate: gate, errorToThrow: HarnessHubError.hubClosed)
    defer {
      wc.session.finalizeHarnessForTermination()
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

    wc.session.select(.tab(harnessTab))
    pumpMain(
      until: { gate.hasEntered && harnessTab.harnessBody?.isConnecting == true },
      "再開接続中へ到達")
    wc.flushChrome()

    XCTAssertEqual(harnessTab.agentState, "working", "接続中ハーネスタブは working を投影する")
    XCTAssertEqual(
      AgentRollup.grandTotal(of: wc.workspaces, adding: [])["working"], 1, "TopBar ロールアップへ計上される")
    let listed = try wc.session.controlListTabs(workspaceId: wc.current.id).get()
    let row = try XCTUnwrap(listed.first { $0["tabId"] as? Int == harnessTab.id })
    XCTAssertEqual(row["agentState"] as? String, "working", "list_tabs も接続中 working を返す")
    XCTAssertEqual(sound.played.count, soundsBefore, "接続中投影では通知音を鳴らさない")
    let workingEvt = try XCTUnwrap(
      (wire.nextResponse()?["result"] as? [String: Any])?["event"] as? [String: Any])
    XCTAssertEqual(workingEvt["value"] as? String, "working")

    gate.release()
    pumpMain(until: { harnessTab.agentState == nil }, "接続失敗後に投影が消去される")
    wc.flushChrome()
    let clearEvt = try XCTUnwrap(
      (wire.nextResponse()?["result"] as? [String: Any])?["event"] as? [String: Any],
      "接続失敗時は agent_state: clear が制御キューへ同期配送される（これが成り立たなくなれば "
        + "testFinalizeHarnessForTerminationSuppressesClearEmitWhileConnecting の barrier 判定も成り立たない）"
    )
    XCTAssertEqual(clearEvt["value"] as? String, "clear")
  }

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

    wc.session.finalizeHarnessForTermination()
    XCTAssertNil(tab.agentState, "前提: cancelResumeTask によりタブ投影自体は消去される")
    wire.barrier()
    gate.release()
  }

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
      conversationId: convId2, cwd: dir,
      binding: .saved(saved, failure: nil), rootKind: .claude)
    defer { body2.detachForClose() }
    var transitions2: [String?] = []
    body2.onEvent = { [unowned body2] event in
      if case .agentChanged = event { transitions2.append(body2.projectedStatus?.state) }
    }
    var savedToken: UInt64 = 0
    body2.beginConnectTask { token in
      savedToken = token
      return Task { _ = await gate.wait(resumeOnCancel: true) }
    }
    XCTAssertEqual(transitions2, ["working"], ".saved 接続試行中も working を投影する")
    body2.attachHub(hub2)
    body2.finishConnectTask(token: savedToken)
    XCTAssertEqual(transitions2, ["working", "idle"], "firstInput なし attachHub で idle へ 1 回遷移")

    let body3 = HarnessTabBody(
      conversationId: UUID(), cwd: dir, binding: .fresh())
    var transitions3: [String?] = []
    body3.onEvent = { [unowned body3] event in
      if case .agentChanged = event { transitions3.append(body3.projectedStatus?.state) }
    }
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
    XCTAssertTrue(transitions3.isEmpty, "detachForClose ではイベントを出さない")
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
              id: "s1", seq: 1, kind: .claude, parentId: nil, agent: nil, agentSource: nil,
              model: "fake-small", agentSessionId: "a1", startSeq: 0, newEntries: [])
          ])))
  }
}
