import Foundation
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class SessionControllerStartConversationTests: OrbeTestCase {
  private typealias Support = HarnessEngineTestSupport

  private let ids = (main: UUID(), other: UUID(), moved: UUID())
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

  private var folder: String { TestScratch.caseDir.path }
  private var adapterCommand: String { "'\(HarnessTestSupport.fakeACPPath)' --cli-style claude" }

  private func start(
    agents: [String] = [], defaultAgent: String? = nil, hasHarnessCLI: Bool = false,
    detects: Bool = true, presence: UserPresence? = nil
  ) throws {
    var global = SettingsLayer()
    for agent in agents {
      global[try XCTUnwrap(SettingKeys.agentLaunchCommand(for: agent))] = agent
    }
    global[SettingKeys.defaultAgent] = defaultAgent
    if hasHarnessCLI {
      try Support.stageBundledOrbeMcp()
      global[SettingKeys.harnessAdapterCommandClaude] = adapterCommand
    }
    SettingsPersistence.saveGlobal(global)
    try FileManager.default.createDirectory(
      atPath: folder + "/other", withIntermediateDirectories: true)
    XCTAssertTrue(
      WorkspacePersistence.save(
        WorkspacesFile(
          version: WorkspacePersistence.version, activeWorkspace: 0,
          workspaces: [
            WorkspaceState(
              name: "main", rootPath: folder, activeTab: 1,
              tabs: [.terminal(cwd: folder, id: 1), .terminal(cwd: "/usr", id: 2)], id: ids.main),
            WorkspaceState(
              name: "other", rootPath: folder + "/other", activeTab: 0,
              tabs: [.terminal(cwd: "/usr", id: 3)], id: ids.other),
            WorkspaceState(
              name: "moved", rootPath: folder + "/moved", activeTab: 0, tabs: [], id: ids.moved),
          ])))
    session =
      if let presence {
        SessionController(terminals: tabTerminals, presence: presence)
      } else {
        SessionController(terminals: tabTerminals)
      }
    session.start()
    if detects { pumpMain(until: { session.agentLauncher.hasResolvedCatalog }, "検出が終わらない") }
  }

  private func request(
    _ agent: String, in workspace: UUID? = nil, prompt: String = "直して"
  ) -> StartConversationRequest {
    StartConversationRequest(
      workspaceId: workspace ?? ids.main, agent: agent, prompt: prompt, requestId: UUID())
  }

  private func finish(
    _ started: RemoteRequestLog.Started<StartConversationReply>,
    confirmStart: @escaping @MainActor () -> Void = {}
  ) throws -> StartConversationReply {
    try Support.awaitMain { await started.finish(.observing(confirmStart: confirmStart)) }
  }

  private func options(in workspace: UUID? = nil) throws -> [StartOptions.Agent] {
    try session.controlStartOptions(workspaceId: workspace ?? ids.main).agents
  }

  private var tabIds: [Int] { session.store.allTabs().map(\.tab.id) }

  private func assertRefused(
    _ code: Int, file: StaticString = #filePath, line: UInt = #line, _ body: () throws -> Void
  ) {
    XCTAssertThrowsError(try body(), file: file, line: line) {
      XCTAssertEqual(($0 as? ControlError)?.code, code, file: file, line: line)
    }
  }

  func testTheAgentsThatCanStartAreListedInOrderWithTheDefault() throws {
    try start(agents: ["agy", "claude", "codex"], defaultAgent: "codex", hasHarnessCLI: true)
    XCTAssertEqual(try options().map(\.id), ["claude", "codex", "agy", "harness"])
    XCTAssertEqual(try options().filter(\.isDefault).map(\.id), ["codex"])
    assertRefused(-32004) { _ = try options(in: UUID()) }
  }

  func testAHarnessWithoutAnyCLIIsNotListedAndLeavesNoDefault() throws {
    try start(agents: ["claude"], defaultAgent: "harness")
    XCTAssertEqual(try options(), [.init(id: "claude", isDefault: false)])
  }

  func testNothingIsListedOrStartedUntilTheAgentsAreDetected() throws {
    let release = DispatchSemaphore(value: 0)
    let previous = ShellPATH.shared
    ShellPATH.shared = ShellPATH(probe: {
      _ = release.wait(timeout: .now() + 10)
      return "/usr/bin:/bin"
    })
    AppStatePersistence.save(AppStateFile(preferredLanguage: "ja"))
    defer {
      release.signal()
      ShellPATH.shared = previous
    }
    try start(agents: ["claude"], detects: false)

    assertRefused(-32000) { _ = try options() }
    let before = tabIds
    let reply = try finish(session.controlStartConversation(request("claude")))
    XCTAssertEqual(
      reply,
      StartConversationReply(
        outcome: .failed, message: "使えるエージェントを検出しています。少し待ってから、もう一度始めてください。"))
    XCTAssertEqual(tabIds, before)
  }

  func testATerminalAgentStartsInTheWorkspaceFolderWithoutChangingTheSelection() throws {
    try start(agents: ["claude", "codex", "agy"])
    for (agent, seat) in [("claude", "--"), ("codex", "--"), ("agy", "-i")] {
      for (index, workspace) in [ids.main, ids.other].enumerated() {
        let selected = session.workspaces.map { session.store.screen.selectedTab(in: $0)?.id }
        let started = try session.controlStartConversation(request(agent, in: workspace))
        let tabId = try XCTUnwrap(started.ifInterrupted.tabId)
        XCTAssertEqual(started.ifInterrupted.outcome, .unknown)
        let tab = try XCTUnwrap(session.workspaces[index].tabs.first { $0.id == tabId })
        XCTAssertFalse(tab.isJobTab)
        let launches = tabTerminals.made.last { $0.tabId == tabId }?.launches
        XCTAssertEqual(launches?.map(\.cwd), [session.workspaces[index].rootPath])
        XCTAssertEqual(
          launches?.map(\.command), ["/bin/sh -c -- '\(agent) \"$@\"' _ \(seat) '直して'"])
        XCTAssertEqual(launches?.first?.env["PATH"], ShellPATH.shared.value())
        XCTAssertEqual(session.activeWorkspace, 0)
        XCTAssertEqual(
          session.workspaces.map { session.store.screen.selectedTab(in: $0)?.id }, selected)

        setReportedState(tab, "working", command: agent)
        XCTAssertEqual(
          try finish(started), StartConversationReply(outcome: .started, tabId: tabId))
      }
    }
  }

  func testAHarnessStartsWithTheFirstInputWithoutChangingTheSelection() throws {
    try start(hasHarnessCLI: true)
    tabTerminals.isUnavailable = true
    let selected = session.activeTab?.id
    for (index, workspace) in [ids.main, ids.other].enumerated() {
      let started = try session.controlStartConversation(
        request("harness", in: workspace, prompt: "!say hello"))
      let tabId = try XCTUnwrap(started.ifInterrupted.tabId)
      XCTAssertEqual(try finish(started), StartConversationReply(outcome: .started, tabId: tabId))
      let tab = try XCTUnwrap(session.workspaces[index].tabs.first { $0.id == tabId })
      XCTAssertEqual(tab.cwd, session.workspaces[index].rootPath)
      guard case .live(let hub) = tab.harnessBody?.binding else {
        return XCTFail("つながっていない")
      }
      Support.waitForOutcomes(in: hub, atLeast: 1)
      XCTAssertTrue(Support.messages(in: hub, sessionId: "s1").contains("hello"))
      XCTAssertEqual(session.activeWorkspace, 0)
      XCTAssertEqual(session.activeTab?.id, selected)
    }
  }

  func testAHarnessBlockedByTrustReturnsTheReasonAndTheCompletionTime() throws {
    try start(hasHarnessCLI: true)
    let project = try TempGitRepo(name: "project")
    session.current.rootPath = project.root
    let started = try session.controlStartConversation(request("harness"))
    session.current.rootPath = folder

    let reply = try finish(started)
    let tabId = try XCTUnwrap(started.ifInterrupted.tabId)
    let row = try XCTUnwrap(session.controlRemoteState().tabs.first { $0.tabId == tabId })
    let target = try XCTUnwrap(HarnessRepositoryTarget.resolve(path: project.root))
    XCTAssertEqual(row.agentState, "done")
    XCTAssertEqual(reply.outcome, .notStarted)
    XCTAssertEqual(reply.tabId, tabId)
    XCTAssertEqual(reply.message, HarnessHubError.repositoryUntrusted(target).localizedDescription)
    XCTAssertEqual(reply.stateChangedAt, try XCTUnwrap(row.stateChangedAt))
  }

  func testAHarnessBlockedByTrustInAForegroundEmptyWorkspaceKeepsTheCompletionTime() throws {
    let user = UserPresenceFake()
    user.reading.secondsSinceOperation = -10
    try start(hasHarnessCLI: true, presence: user.presence)
    for tab in Array(session.current.tabs) { session.closeTab(tab, origin: .gesture) }
    XCTAssertTrue(session.current.tabs.isEmpty)
    XCTAssertNil(session.activeTab)
    session.attention.screenDidChange(ScreenVisibility(isKey: true))

    let project = try TempGitRepo(name: "project")
    session.current.rootPath = project.root
    session.harnessConfigStore.workspaceRoots = { [] }
    let req = request("harness")
    let log = RemoteRequestLog(directory: TestScratch.caseDir)
    let key = RemoteRequestKey(deviceKey: Data([1]), requestId: req.requestId)
    let reply = try Support.awaitMain {
      try await log.run(
        key, verb: RemoteRequestLog.startVerb,
        ifInterrupted: StartConversationReply(outcome: .unknown), conversation: req
      ) { () throws(ControlError) in
        try self.session.controlStartConversation(req)
      }.get()
    }
    session.current.rootPath = folder

    let tabId = try XCTUnwrap(reply.tabId)
    let tab = try XCTUnwrap(session.current.tabs.first { $0.id == tabId })
    XCTAssertTrue(session.activeTab === tab, "前提: 空の workspace で開いたタブが選択される")
    XCTAssertNil(tab.agentStatus, "前提: 前面表示で同期的に既読消費される")
    let expectedAt = try XCTUnwrap(tab.harnessBody?.connectFailureStateChangedAt)
    let expectedTimestamp = RemoteTimestamp(expectedAt)
    XCTAssertEqual(reply.outcome, .notStarted)
    XCTAssertEqual(reply.stateChangedAt, expectedTimestamp)
    let startRow = try XCTUnwrap(
      log.addStarts(to: session.controlRemoteState()).starts.first { $0.startId == req.requestId })
    XCTAssertEqual(startRow.stateChangedAt, expectedTimestamp)
  }

  func testAFirstInputReportedAsFailedIsNotResentUntilItIsSentAgainOnTheMac() throws {
    try start(hasHarnessCLI: true)
    func setAdapter(_ command: String) {
      session.settingsStore.applyGlobal(
        SettingChange(SettingKeys.harnessAdapterCommandClaude, command))
    }
    func recoverAdapter() -> Set<HarnessAgentKind> {
      setAdapter(adapterCommand)
      return session.reconcileHarnessTabsAfterChange(
        .adapterCommandChanged(kind: .claude, scope: .global, workspaceId: ids.main))
    }

    let started = try session.controlStartConversation(request("harness"))
    setAdapter("")
    var hasStarted = false
    XCTAssertEqual(try finish(started) { hasStarted = true }.outcome, .failed)
    let tab = try XCTUnwrap(
      session.current.tabs.first { $0.id == started.ifInterrupted.tabId })
    let body = try XCTUnwrap(tab.harnessBody)
    session.select(tab)
    let kept = try XCTUnwrap(body.stash.items.first)
    XCTAssertEqual(kept.text, "直して")
    XCTAssertEqual(body.failedFirstInput, .stash(kept), "Mac で再試行できる")

    XCTAssertEqual(recoverAdapter(), [], "デバイスに失敗と返した指示は送らない")
    XCTAssertEqual(body.stash.items, [kept])

    setAdapter("")
    XCTAssertFalse(session.submitFreshFirstInput(.stash(kept), for: tab), "前提: 接続を開始できない")
    XCTAssertFalse(hasStarted)
    XCTAssertEqual(recoverAdapter(), [.claude], "Mac で送った指示は送り直す")
    pumpMain(until: { hasStarted }, "失敗の後に始まったことが伝わらない")
  }

  func testAnAgentThatHasNotStartedOrHasEndedIsReportedWithItsTab() throws {
    try start(agents: ["agy", "claude"])
    let waiting = try session.controlStartConversation(request("agy"))
    let waitingId = try XCTUnwrap(waiting.ifInterrupted.tabId)
    let waitingTab = try XCTUnwrap(session.current.tabs.first { $0.id == waitingId })
    setReportedState(waitingTab, "waiting", command: "agy")
    var hasStarted = false
    XCTAssertEqual(
      try finish(waiting) { hasStarted = true },
      StartConversationReply(outcome: .notStarted, tabId: waitingId))
    nextTurn()
    XCTAssertFalse(hasStarted)
    setReportedState(waitingTab, "working", command: "agy")
    pumpMain(until: { hasStarted }, "応答の後に始まったことが伝わらない")

    let ended = try session.controlStartConversation(request("claude"))
    let endedId = try XCTUnwrap(ended.ifInterrupted.tabId)
    tabTerminals.made.last { $0.tabId == endedId }?.onEvent?(.closeRequested)
    XCTAssertEqual(
      try finish(ended),
      StartConversationReply(
        outcome: .failed, tabId: endedId, message: "エージェントが終了したか、タブが閉じられました。"))
  }

  func testAConversationThatCannotStartOpensNoTabAndGivesTheReason() throws {
    try start(agents: ["claude"], hasHarnessCLI: true)
    let before = tabIds
    func assertFails(
      _ request: StartConversationRequest, _ message: String, line: UInt = #line
    ) throws {
      let started = try session.controlStartConversation(request)
      let expected = StartConversationReply(outcome: .failed, message: message)
      XCTAssertEqual(started.ifInterrupted, expected, line: line)
      XCTAssertEqual(try finish(started), expected, line: line)
      XCTAssertEqual(tabIds, before, line: line)
    }

    assertRefused(-32004) {
      _ = try session.controlStartConversation(request("claude", in: UUID()))
    }
    let unavailable = "このエージェントは、この workspace では使えません。"
    try assertFails(request("codex"), unavailable)
    try assertFails(request("/bin/sh"), unavailable)
    try assertFails(request("claude", in: ids.moved), "フォルダが存在しません")
    tabTerminals.isUnavailable = true
    try assertFails(
      request("claude"), "端末を開けません。Mac で Orbe の端末の状態を確認してください。")
    session.beginTerminationGuard()
    try assertFails(request("harness"), "Orbe を終了したため、始められませんでした。")
  }
}

extension SessionControllerStartConversationTests {
  func testAFailedHarnessStartIncludesCompletionTimeAndDismissClearsOnlyMatchingAttempt() throws {
    try start(hasHarnessCLI: true)
    let started = try session.controlStartConversation(request("harness"))
    session.settingsStore.applyGlobal(SettingChange(SettingKeys.harnessAdapterCommandClaude, ""))

    let reply = try finish(started)
    let tabId = try XCTUnwrap(reply.tabId)
    let tab = try XCTUnwrap(session.current.tabs.first { $0.id == tabId })
    let body = try XCTUnwrap(tab.harnessBody)
    let row = try XCTUnwrap(session.controlRemoteState().tabs.first { $0.tabId == tabId })
    let failedAt = try XCTUnwrap(reply.stateChangedAt)
    XCTAssertEqual(reply.outcome, .failed)
    XCTAssertNotNil(reply.message)
    XCTAssertEqual(row.agentState, "done")
    XCTAssertEqual(failedAt, row.stateChangedAt)

    let wrongAt = RemoteTimestamp(failedAt.date.addingTimeInterval(10))
    session.controlDismissStart(tabId: tabId, stateChangedAt: wrongAt)
    XCTAssertTrue(body.hasUnreadConnectFailure)
    XCTAssertEqual(tab.agentStatus?.state, "done")

    session.controlDismissStart(tabId: tabId, stateChangedAt: failedAt)
    XCTAssertFalse(body.hasUnreadConnectFailure)
    XCTAssertNil(tab.agentStatus)

    let retryAt = failedAt.date.addingTimeInterval(20)
    body.now = { retryAt }
    body.failFreshConnectImmediately(
      draft: HarnessDraftConfig(kind: .claude), environment: .empty,
      failure: .adapterNotInstalled(.claude), pendingFirstInput: .composer("再試行"))
    XCTAssertTrue(body.hasUnreadConnectFailure)
    session.controlDismissStart(tabId: tabId, stateChangedAt: failedAt)
    XCTAssertTrue(body.hasUnreadConnectFailure)
    XCTAssertEqual(tab.agentStatus?.state, "done")
  }

  func testABlockedHarnessStartDismissClearsOnlyMatchingAttempt() throws {
    try start(hasHarnessCLI: true)
    let project = try TempGitRepo(name: "project")
    session.current.rootPath = project.root
    let started = try session.controlStartConversation(request("harness"))
    session.current.rootPath = folder

    let reply = try finish(started)
    let tabId = try XCTUnwrap(reply.tabId)
    let tab = try XCTUnwrap(session.current.tabs.first { $0.id == tabId })
    let body = try XCTUnwrap(tab.harnessBody)
    let blockedAt = try XCTUnwrap(reply.stateChangedAt)
    XCTAssertEqual(reply.outcome, .notStarted)
    XCTAssertTrue(body.hasUnreadConnectFailure)
    XCTAssertEqual(tab.agentStatus?.state, "done")

    let wrongAt = RemoteTimestamp(blockedAt.date.addingTimeInterval(10))
    session.controlDismissStart(tabId: tabId, stateChangedAt: wrongAt)
    XCTAssertTrue(body.hasUnreadConnectFailure)
    XCTAssertEqual(tab.agentStatus?.state, "done")

    session.controlDismissStart(tabId: tabId, stateChangedAt: blockedAt)
    XCTAssertFalse(body.hasUnreadConnectFailure)
    XCTAssertNil(tab.agentStatus)
    XCTAssertNotNil(body.connectFailure)

    let retryAt = blockedAt.date.addingTimeInterval(20)
    body.now = { retryAt }
    body.failFreshConnectImmediately(
      draft: HarnessDraftConfig(kind: .claude), environment: .empty,
      failure: .adapterNotInstalled(.claude), pendingFirstInput: .composer("再試行"))
    XCTAssertTrue(body.hasUnreadConnectFailure)
    session.controlDismissStart(tabId: tabId, stateChangedAt: blockedAt)
    XCTAssertTrue(body.hasUnreadConnectFailure)
    XCTAssertEqual(tab.agentStatus?.state, "done")
  }
}
