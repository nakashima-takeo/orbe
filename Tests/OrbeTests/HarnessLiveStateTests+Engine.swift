import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessLiveStateTests {
  func testTurnMetaMonotonicDurationAndRestartPersistence() throws {
    let store = HarnessConversationStore.open(pruneOnOpen: false)
    defer { store.close() }
    let provider = StubHarnessContextProvider()
    provider.registerAgent(
      HarnessAgentDefinition(
        identity: HarnessAgentIdentity(name: "worker", source: .user),
        instructions: "work"))
    let registry = HarnessHubRegistry(store: store)
    defer { Support.shutdownAll(registry) }
    Support.prioritize(registry, Support.fake(.codex))

    let hub = try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(
          kind: .claude, model: "fake-small", contextProvider: provider, store: store))
    }
    var uptime: TimeInterval = 100.0
    var step = 0
    hub.monotonicNow = {
      step += 1
      return step == 1 ? uptime : uptime + 2.3456
    }

    hub.submitHuman("!say first-meta")
    Support.waitForOutcomes(in: hub, atLeast: 1)

    step = 0
    uptime = 500.0
    hub.monotonicNow = {
      step += 1
      return step == 1 ? uptime : uptime - 5.0
    }
    hub.submitHuman("!say second-meta")
    Support.waitForOutcomes(in: hub, atLeast: 2)

    var childTick: TimeInterval = 900.0
    hub.monotonicNow = {
      childTick += 0.5
      return childTick
    }
    hub.submitHuman(
      try Support.toolLine("Agent", ["agent": "worker", "prompt": "!say child-meta"]))
    Support.waitForOutcomes(in: hub, sessionId: "s2", atLeast: 1)
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 4)

    try verifyTurnMetaPersistenceAndResumedBaseline(
      hub: hub, store: store, registry: registry, provider: provider)
  }

  func testLivePhaseDerivationAndActivityStartedAtConvergence() throws {
    let dir = TestScratch.caseDir
    let gate1 = dir.appendingPathComponent("phase-gate-1").path
    let gate2 = dir.appendingPathComponent("phase-gate-2").path
    let script = try makeLiveProgressScript(
      named: "live_phases.py", gate1Path: gate1, gate2Path: gate2)
    let provider = StubHarnessContextProvider()
    provider.registerAgent(
      HarnessAgentDefinition(
        identity: HarnessAgentIdentity(name: "worker", source: .user),
        instructions: "work"))

    let registry = HarnessHubRegistry()
    defer {
      FileManager.default.createFile(atPath: gate1, contents: Data())
      FileManager.default.createFile(atPath: gate2, contents: Data())
      Support.shutdownAll(registry)
    }

    let hub = try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(
          launcher: { _ in
            HarnessAdapterCommand(
              executable: script, arguments: [], environment: ["PATH": "/usr/bin:/bin"])
          },
          contextProvider: provider))
    }

    var clock = Date(timeIntervalSince1970: 1_000)
    hub.now = { clock }

    XCTAssertEqual(
      hub.liveProgress(forSession: "s1"),
      HarnessSessionLiveProgress(sessionId: "s1", phase: .idle, tool: nil, turnStartedAt: nil))

    try verifyActivePhasesPermissionRetentionAndQueuedTurnReset(
      hub: hub, gate1: gate1, gate2: gate2, setClock: { clock = $0 })
    try verifyWaitingChildContinuousAndTerminalResets(provider: provider, registry: registry)
  }

  func testHiddenChildDiffSuppressionNoFakeEndTurnAndEventOrdering() throws {
    let gate1 = TestScratch.caseDir.appendingPathComponent("child-diff-gate-1").path
    let gate2 = TestScratch.caseDir.appendingPathComponent("child-diff-gate-2").path
    let script = try makeLiveProgressScript(
      named: "child_diff.py", gate1Path: gate1, gate2Path: gate2)
    let registry = HarnessHubRegistry()
    defer {
      FileManager.default.createFile(atPath: gate1, contents: Data())
      FileManager.default.createFile(atPath: gate2, contents: Data())
      Support.shutdownAll(registry)
    }
    let hub = try openHubWithScriptedChild(registry: registry, childScript: script)

    enum RecordedEvent: Equatable {
      case liveProgress(sessionId: String, phase: HarnessLivePhase, tool: HarnessLiveToolDetail?)
      case pending(sessionId: String)
    }
    var childEvents: [RecordedEvent] = []
    _ = hub.addObserver { event in
      switch event {
      case .liveProgressChanged(let progress) where progress.sessionId == "s2":
        childEvents.append(
          .liveProgress(
            sessionId: progress.sessionId, phase: progress.phase, tool: progress.tool))
      case .pendingChanged(let sid) where sid == "s2":
        childEvents.append(.pending(sessionId: sid))
      default:
        break
      }
    }

    let startChild = try Support.toolLine("Agent", ["agent": "scripted", "prompt": "MULTI_CHUNK"])
    hub.submitHuman(startChild)
    Support.waitForOutcomes(in: hub, sessionId: "s2", atLeast: 1)
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 2)

    let transitions = childEvents.compactMap { event -> (HarnessLivePhase, String?)? in
      if case .liveProgress(_, let phase, let tool) = event {
        return (phase, tool?.summary)
      }
      return nil
    }
    XCTAssertEqual(
      transitions.map(\.0),
      [.thinking, .runningTool, .runningTool, .runningTool, .waitingResponse, .streaming],
      "無変化チャンクと startTurn/endTurn で重複・偽の liveProgressChanged を発火しない")
    XCTAssertEqual(transitions.map(\.1), [nil, "cargo test", "README.md", "cargo test", nil, nil])

    for (idx, event) in childEvents.enumerated() {
      if case .liveProgress = event {
        XCTAssertTrue(idx + 1 < childEvents.count)
        XCTAssertEqual(
          childEvents[idx + 1], .pending(sessionId: "s2"),
          "liveProgressChanged は pendingChanged より先に配信される")
      }
    }
  }

  private func verifyTurnMetaPersistenceAndResumedBaseline(
    hub: HarnessHub,
    store: HarnessConversationStore,
    registry: HarnessHubRegistry,
    provider: StubHarnessContextProvider
  ) throws {
    let rootMetas = completedMetas(in: hub.entries(forSession: "s1"))
    XCTAssertEqual(rootMetas.count, 4)
    XCTAssertEqual(
      rootMetas[0], HarnessTurnMeta(kind: .claude, model: "fake-small", durationMs: 2_346))
    XCTAssertEqual(rootMetas[1], HarnessTurnMeta(kind: .claude, model: "fake-small", durationMs: 0))

    let childMetas = completedMetas(in: hub.entries(forSession: "s2"))
    XCTAssertEqual(childMetas.count, 1)
    XCTAssertEqual(childMetas[0]?.kind, .codex)
    XCTAssertEqual(childMetas[0]?.durationMs, 500)

    let convId = hub.conversationId
    Support.shutdownAll(registry)
    let loaded = try store.loadConversation(id: convId)
    XCTAssertEqual(completedMetas(in: loaded.sessions[0].entries), rootMetas)
    XCTAssertEqual(completedMetas(in: loaded.sessions[1].entries), childMetas)

    let resumed = try Support.awaitMain {
      try await registry.openResumed(
        saved: loaded,
        options: Support.makeResumeOptions(contextProvider: provider, store: store))
    }
    XCTAssertEqual(
      resumed.liveProgress(forSession: "s1"),
      HarnessSessionLiveProgress(sessionId: "s1", phase: .completed, tool: nil, turnStartedAt: nil))
    XCTAssertEqual(
      resumed.liveProgress(forSession: "s2"),
      HarnessSessionLiveProgress(sessionId: "s2", phase: .completed, tool: nil, turnStartedAt: nil))
  }

  private func completedMetas(in entries: [HarnessEntry]) -> [HarnessTurnMeta?] {
    entries.compactMap { entry -> HarnessTurnMeta?? in
      if case .outcome(.completed(_, _, _, let meta)) = entry { return .some(meta) }
      return nil
    }
  }

  private func verifyActivePhasesPermissionRetentionAndQueuedTurnReset(
    hub: HarnessHub,
    gate1: String,
    gate2: String,
    setClock: (Date) -> Void
  ) throws {
    let t1 = Date(timeIntervalSince1970: 2_000)
    setClock(t1)
    hub.submitHuman("GATE_PHASES")
    pumpMain(
      until: { hub.liveProgress(forSession: "s1")?.phase == .thinking },
      "thinking 到達")
    XCTAssertEqual(hub.liveProgress(forSession: "s1")?.turnStartedAt, t1)
    XCTAssertEqual(hub.liveThoughtExcerpt(forSession: "s1"), "方針を考える")

    let perm = try Support.waitForPermission(in: hub, title: "gate-perm")
    XCTAssertEqual(
      hub.liveProgress(forSession: "s1"),
      HarnessSessionLiveProgress(sessionId: "s1", phase: .idle, tool: nil, turnStartedAt: nil),
      "許可待ち中は .idle / turnStartedAt == nil")

    setClock(Date(timeIntervalSince1970: 2_500))
    try hub.answer(inquiryId: perm.id, with: .permission(optionId: "allow"))
    pumpMain(
      until: { hub.liveProgress(forSession: "s1")?.phase == .runningTool },
      "許可後にツール実行中へ到達")
    XCTAssertEqual(
      hub.liveProgress(forSession: "s1")?.turnStartedAt, t1,
      "許可待ちを挟んでも元の連続稼働開始時刻を維持する")
    XCTAssertEqual(
      hub.liveProgress(forSession: "s1")?.tool,
      HarnessLiveToolDetail(verb: "Read", summary: "README.md"))

    let t2 = Date(timeIntervalSince1970: 3_000)
    setClock(t2)
    hub.submitHuman("GATE_SECOND")
    FileManager.default.createFile(atPath: gate1, contents: Data())
    pumpMain(
      until: {
        hub.liveProgress(forSession: "s1")?.tool
          == HarnessLiveToolDetail(verb: "Bash", summary: "second-turn")
      },
      "予約入力による 2 ターン目のツール実行へ到達")
    XCTAssertEqual(
      hub.liveProgress(forSession: "s1")?.turnStartedAt, t2,
      "待ち空のターン完了直後の連続次ターンは旧時刻を引き継がず新時刻 t2 で開始する")

    FileManager.default.createFile(atPath: gate2, contents: Data())
    Support.waitForOutcomes(in: hub, atLeast: 2)
    XCTAssertEqual(
      hub.liveProgress(forSession: "s1"),
      HarnessSessionLiveProgress(sessionId: "s1", phase: .completed, tool: nil, turnStartedAt: nil),
      "親通常完了後は .completed / turnStartedAt == nil")
  }

  private func verifyWaitingChildContinuousAndTerminalResets(
    provider: StubHarnessContextProvider,
    registry: HarnessHubRegistry
  ) throws {
    let hub2 = try Support.awaitMain {
      try await registry.openNew(Support.makeOptions(contextProvider: provider))
    }
    var clock = Date(timeIntervalSince1970: 4_000)
    hub2.now = { clock }

    let hangChild = try Support.toolLine("Agent", ["agent": "worker", "prompt": "!say hi\n!hang"])
    hub2.submitHuman(hangChild)
    pumpMain(until: { hub2.sessionSnapshot(id: "s1")?.state == .waitingChild }, "親 waitingChild")
    let parentProgress = try XCTUnwrap(hub2.liveProgress(forSession: "s1"))
    XCTAssertEqual(parentProgress.phase, .waitingChild)
    XCTAssertEqual(parentProgress.turnStartedAt, Date(timeIntervalSince1970: 4_000))

    clock = Date(timeIntervalSince1970: 4_500)
    _ = hub2.interrupt()
    pumpMain(until: { hub2.sessionSnapshot(id: "s1")?.state == .cancelled }, "中断完了")
    XCTAssertEqual(
      hub2.liveProgress(forSession: "s1"),
      HarnessSessionLiveProgress(sessionId: "s1", phase: .idle, tool: nil, turnStartedAt: nil))

    try verifyWaitingUserFailedAndDeadlockResets(hub: hub2, setClock: { clock = $0 })
  }

  private func verifyWaitingUserFailedAndDeadlockResets(
    hub: HarnessHub,
    setClock: (Date) -> Void
  ) throws {
    setClock(Date(timeIntervalSince1970: 5_000))
    let askUser = try Support.toolLine(
      "AskUserQuestion",
      [
        "questions": [
          [
            "question": "どちらにしますか", "header": "選択",
            "options": [["label": "A", "description": "案A"]], "multiSelect": false,
          ]
        ]
      ])
    hub.submitHuman(askUser)
    pumpMain(until: { hub.sessionSnapshot(id: "s1")?.state == .waitingUser }, "親 waitingUser")
    XCTAssertEqual(
      hub.liveProgress(forSession: "s1"),
      HarnessSessionLiveProgress(sessionId: "s1", phase: .idle, tool: nil, turnStartedAt: nil),
      ".waitingUser では .idle / turnStartedAt == nil へ収束する")
    let qId = try XCTUnwrap(hub.currentInquiry?.id)
    let outcomesBeforeAnswer = Support.outcomeCount(in: hub)
    try hub.answer(inquiryId: qId, with: .question(answers: ["A"]))
    Support.waitForOutcomes(in: hub, atLeast: outcomesBeforeAnswer + 1)

    let outcomesBeforeFail = Support.outcomeCount(in: hub)
    hub.submitHuman("!stop max_tokens")
    Support.waitForOutcomes(in: hub, atLeast: outcomesBeforeFail + 1)
    XCTAssertEqual(hub.sessionSnapshot(id: "s1")?.state, .failed)
    XCTAssertEqual(
      hub.liveProgress(forSession: "s1"),
      HarnessSessionLiveProgress(sessionId: "s1", phase: .idle, tool: nil, turnStartedAt: nil))

    let askParent = try Support.toolLine("AskParent", ["question": "help"])
    let startParentWaiter = try Support.toolLine("Agent", ["agent": "worker", "prompt": askParent])
    hub.submitHuman(startParentWaiter)
    pumpMain(until: { !hub.deadlockedChildIds.isEmpty }, "waitingParent 膠着成立")
    let waitingChildId = try XCTUnwrap(hub.deadlockedChildIds.first)
    XCTAssertEqual(
      hub.liveProgress(forSession: waitingChildId),
      HarnessSessionLiveProgress(
        sessionId: waitingChildId, phase: .idle, tool: nil, turnStartedAt: nil))
  }
}
