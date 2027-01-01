import Foundation
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class ConversationStartTests: OrbeTestCase {
  private typealias Support = HarnessEngineTestSupport

  private var tabTerminals = TabTerminalsFake()
  private var session: SessionController!

  override func setUpWithError() throws {
    try super.setUpWithError()
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
    tabTerminals = TabTerminalsFake()
  }

  override func tearDown() {
    session.beginTerminationGuard()
    Support.awaitMainVoid { await self.session.beginShutdownAllHarnesses().value }
    session.finalizeHarnessForTermination()
    session = nil
    super.tearDown()
  }

  private func start(hasHarnessCLI: Bool = false) throws {
    if hasHarnessCLI {
      try Support.stageBundledOrbeMcp()
      var global = SettingsLayer()
      global[SettingKeys.harnessAdapterCommandClaude] =
        "'\(HarnessTestSupport.fakeACPPath)' --cli-style claude"
      SettingsPersistence.saveGlobal(global)
    }
    XCTAssertTrue(
      WorkspacePersistence.save(
        WorkspacesFile(
          version: WorkspacePersistence.version, activeWorkspace: 0,
          workspaces: [
            WorkspaceState(name: "main", rootPath: TestScratch.caseDir.path, activeTab: 0, tabs: [])
          ])))
    session = SessionController(terminals: tabTerminals)
    session.start()
  }

  private func openTerminal() throws -> WorkspaceTab {
    try XCTUnwrap(session.openTab(workspaceIndex: 0, cwd: "/tmp", command: "claude")).tab
  }

  private func openHarness(in folder: String? = nil) throws -> WorkspaceTab {
    try XCTUnwrap(
      session.launchHarnessTab(
        workspaceIndex: 0, cwd: folder ?? session.current.rootPath, firstInput: "!say hello")
    ).tab
  }

  private func outcome(
    of tab: WorkspaceTab, limit: Duration = .seconds(600), file: StaticString = #filePath,
    line: UInt = #line, after change: () -> Void = {}
  ) throws -> ConversationStart {
    var outcome: ConversationStart?
    Task { outcome = await session.conversationStart(of: tab, terminalLimit: limit) }
    nextTurn(file: file, line: line)
    change()
    pumpMain(until: { outcome != nil }, "決まらない", file: file, line: line)
    return try XCTUnwrap(outcome, file: file, line: line)
  }

  func testATerminalAgentHasStartedWhenItReportsWork() throws {
    try start()
    for state in ["working", "done"] {
      let tab = try openTerminal()
      let result = try outcome(of: tab) {
        setReportedState(tab, "idle")
        nextTurn()
        XCTAssertEqual(session.conversationStartWaits.count, 1, "idle は起動の報告")
        setReportedState(tab, state)
      }
      XCTAssertEqual(result, .started, state)
      XCTAssertEqual(try outcome(of: tab), .started, "\(state) になった後に待ち始める")
    }
  }

  func testAWaitCountsAsStartedOnlyWithinAConversation() throws {
    try start()
    let trusting = try openTerminal()
    XCTAssertEqual(
      try outcome(of: trusting) { setReportedState(trusting, "waiting", command: "agy") },
      .blocked(nil))
    let asking = try openTerminal()
    XCTAssertEqual(
      try outcome(of: asking) { setReportedState(asking, "waiting", sessionId: "s-1") }, .started)
  }

  func testATerminalAgentThatEndsHasFailed() throws {
    try start()
    let staying = try openTerminal()
    XCTAssertEqual(
      try outcome(of: staying) { staying.terminalBody?.terminal.onEvent?(.exitedStayingOpen) },
      .failed("エージェントが起動の直後に終了しました。"))
    let closing = try openTerminal()
    XCTAssertEqual(
      try outcome(of: closing) { closing.terminalBody?.terminal.onEvent?(.closeRequested) },
      .failed("エージェントが終了したか、タブが閉じられました。"))
    XCTAssertEqual(
      try outcome(of: closing), .failed("エージェントが終了したか、タブが閉じられました。"),
      "閉じた後に待ち始める")

    tabTerminals.statusOnStart = .launchFailed(.unreadableInput)
    XCTAssertEqual(
      try outcome(of: openTerminal()),
      .failed("端末の起動失敗\nghostty の設定 input のファイルを読み込めません。"))
  }

  func testOnlyATerminalAgentIsGivenUpOnAfterTheLimit() throws {
    try start(hasHarnessCLI: true)
    XCTAssertEqual(try outcome(of: openTerminal(), limit: .zero), .timedOut)
    XCTAssertEqual(try outcome(of: openHarness(), limit: .zero), .started)
  }

  func testAHarnessThatCannotConnectGivesTheReason() throws {
    try start()
    XCTAssertEqual(
      try outcome(of: openHarness()),
      .failed(HarnessConnectFailure.adapterNotInstalled(nil).localizedMessage(.ja)))
  }

  func testAHarnessConnectionThatIsCutOffHasFailed() throws {
    try start(hasHarnessCLI: true)
    let cancelled = try openHarness()
    XCTAssertEqual(
      try outcome(of: cancelled) { session.cancelFreshHarnessConnect(for: cancelled) },
      .failed("接続が取り消されました。"))
    let closed = try openHarness()
    XCTAssertEqual(
      try outcome(of: closed) { session.closeTab(closed, origin: .gesture) },
      .failed("エージェントが終了したか、タブが閉じられました。"))
  }

  func testAHarnessInARepositoryThatIsNotTrustedIsBlocked() throws {
    try start(hasHarnessCLI: true)
    let library = try TempGitRepo(name: "library")
    let target = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: library.root))
    let expectedReason = HarnessHubError.repositoryUntrusted(target).localizedDescription

    let syncTab = try openHarness(in: library.root)
    guard case .blocked(let reason?, let stateChangedAt?) = try outcome(of: syncTab) else {
      return XCTFail("信頼していないリポジトリで始まった")
    }
    XCTAssertEqual(reason, expectedReason)
    XCTAssertEqual(stateChangedAt, syncTab.agentStatus?.stateChangedAt)

    let asyncTab = try XCTUnwrap(
      session.openHarnessTab(workspaceIndex: 0, cwd: library.root, selects: false)
    ).tab
    let body = try XCTUnwrap(asyncTab.harnessBody)
    var clock = Date(timeIntervalSince1970: 1_000)
    body.now = { clock }
    let gate = AsyncGate()
    defer { gate.release() }
    var token: UInt64 = 0
    body.beginConnectTask(
      initialBinding: .fresh(draft: HarnessDraftConfig(kind: .claude)),
      pendingFirstInput: .composer("!say hello")
    ) {
      token = $0
      return Task { _ = await gate.wait(resumeOnCancel: true) }
    }
    XCTAssertEqual(asyncTab.agentStatus?.state, "working")
    XCTAssertEqual(asyncTab.agentStatus?.stateChangedAt, clock)

    let failedAt = Date(timeIntervalSince1970: 1_500)
    clock = failedAt
    let asyncOutcome = try outcome(of: asyncTab) {
      body.failConnectTask(
        token: token,
        binding: .fresh(
          draft: HarnessDraftConfig(kind: .claude), failure: .repositoryUntrusted(target)),
        recoverUnsentFirstInput: true)
    }
    XCTAssertEqual(asyncOutcome, .blocked(expectedReason, stateChangedAt: failedAt))
    XCTAssertEqual(asyncTab.agentStatus?.stateChangedAt, failedAt)
  }

  private struct AgentSnapshot: Equatable {
    let state: String?
    let changedAt: Date?
    let rootKind: HarnessAgentKind?
  }

  private func startReply(for start: ConversationStart, tabId: Int) -> StartConversationReply {
    switch start {
    case .blocked(let reason, let at):
      StartConversationReply(
        outcome: .notStarted, tabId: tabId, message: reason,
        stateChangedAt: at.map(RemoteTimestamp.init))
    case .started: StartConversationReply(outcome: .started, tabId: tabId)
    case .timedOut: StartConversationReply(outcome: .notStarted, tabId: tabId)
    case .failed(let reason):
      StartConversationReply(outcome: .failed, tabId: tabId, message: reason)
    }
  }

  private func startLoggedConversation(
    for tab: WorkspaceTab, request: StartConversationRequest, in log: RemoteRequestLog
  ) async -> StartConversationReply? {
    let key = RemoteRequestKey(deviceKey: Data([1]), requestId: request.requestId)
    let fallback = StartConversationReply(outcome: .unknown, tabId: tab.id)
    return try? await log.run(
      key, verb: RemoteRequestLog.startVerb, ifInterrupted: fallback, conversation: request
    ) { () throws(ControlError) in
      RemoteRequestLog.Started(ifInterrupted: fallback) { _ in
        self.startReply(
          for: await self.session.conversationStart(of: tab, terminalLimit: .seconds(600)),
          tabId: tab.id)
      }
    }.get()
  }

  func testAFallbackHarnessBlockedByTrustSettlesAfterProjectionWithTimestamp() throws {
    try start(hasHarnessCLI: true)
    let library = try TempGitRepo(name: "library")
    let target = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: library.root))
    let tab = try XCTUnwrap(
      session.openHarnessTab(workspaceIndex: 0, cwd: library.root, selects: false)
    ).tab
    let body = try XCTUnwrap(tab.harnessBody)
    var clock = Date(timeIntervalSince1970: 1_000)
    body.now = { clock }
    let gate = AsyncGate()
    defer { gate.release() }
    var token: UInt64 = 0
    body.beginConnectTask(
      initialBinding: .fresh(draft: HarnessDraftConfig(kind: .claude)),
      connectingTarget: HarnessConnectTarget(kind: .codex, model: nil),
      pendingFirstInput: .composer("!say hello")
    ) {
      token = $0
      return Task { _ = await gate.wait(resumeOnCancel: true) }
    }
    XCTAssertEqual(body.rootKind, .codex)

    var observed: [AgentSnapshot] = []
    let previousOnChange = session.onChange
    session.onChange = { change in
      previousOnChange?(change)
      if case .tab(.agentChanged, let changedTab) = change, changedTab === tab {
        observed.append(
          AgentSnapshot(
            state: changedTab.agentStatus?.state, changedAt: changedTab.agentStatus?.stateChangedAt,
            rootKind: body.rootKind))
      }
    }

    let req = StartConversationRequest(
      workspaceId: session.current.id, agent: "harness", prompt: "!say hello", requestId: UUID())
    let log = RemoteRequestLog(directory: TestScratch.caseDir)
    var reply: StartConversationReply?
    let running = Task { @MainActor in
      reply = await self.startLoggedConversation(for: tab, request: req, in: log)
    }
    pumpMain(until: { !session.conversationStartWaits.isEmpty }, "待機登録されない")

    let failedAt = Date(timeIntervalSince1970: 1_500)
    clock = failedAt
    body.failConnectTask(
      token: token,
      binding: .fresh(
        draft: HarnessDraftConfig(kind: .claude), failure: .repositoryUntrusted(target)),
      recoverUnsentFirstInput: true)
    pumpMain(until: { reply != nil }, "開始結果が確定しない")
    Support.awaitMainVoid { await running.value }

    let expectedTimestamp = RemoteTimestamp(failedAt)
    XCTAssertEqual(observed, [AgentSnapshot(state: "done", changedAt: failedAt, rootKind: .claude)])
    XCTAssertEqual(
      reply,
      StartConversationReply(
        outcome: .notStarted, tabId: tab.id,
        message: HarnessHubError.repositoryUntrusted(target).localizedDescription,
        stateChangedAt: expectedTimestamp))
    let startRow = try XCTUnwrap(
      log.addStarts(to: session.controlRemoteState()).starts.first { $0.startId == req.requestId })
    XCTAssertEqual(startRow.stateChangedAt, expectedTimestamp)
  }

  func testASavedHarnessBlockedByTrustDoesNotCarryWorkingTimestamp() throws {
    try start(hasHarnessCLI: true)
    let library = try TempGitRepo(name: "library")
    let target = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: library.root))
    let expectedReason = HarnessHubError.repositoryUntrusted(target).localizedDescription

    let tab = try XCTUnwrap(
      session.openHarnessTab(workspaceIndex: 0, cwd: library.root, selects: false)
    ).tab
    let body = try XCTUnwrap(tab.harnessBody)
    let stamp = Date(timeIntervalSince1970: 1_000)
    let saved = HarnessSavedConversation(
      id: body.conversationId.uuidString, cwd: library.root, workspaceId: session.current.id,
      workspaceRootPath: session.current.rootPath, title: "再開", createdAt: stamp, updatedAt: stamp,
      closure: nil, sessions: [])
    body.now = { stamp }
    let gate = AsyncGate()
    defer { gate.release() }
    var token: UInt64 = 0
    body.beginConnectTask(initialBinding: .saved(saved, failure: nil)) {
      token = $0
      return Task { _ = await gate.wait(resumeOnCancel: true) }
    }
    XCTAssertEqual(tab.agentStatus?.state, "working")

    let result = try outcome(of: tab) {
      body.failConnectTask(
        token: token,
        binding: .saved(saved, failure: .repositoryUntrusted(target)),
        recoverUnsentFirstInput: false)
    }
    XCTAssertEqual(result, .blocked(expectedReason, stateChangedAt: nil))
    XCTAssertNil(tab.agentStatus)
  }
}
