import Foundation
import OrbeRemoteWire
import OrbeTerminalCore
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class SessionControllerInstructionTests: OrbeTestCase {
  private typealias Support = HarnessEngineTestSupport

  private struct Scene {
    let name: String
    let isListed: Bool
    let takesPrompt: Bool
    let enter: () -> Void

    init(_ name: String, isListed: Bool, takesPrompt: Bool, _ enter: @escaping () -> Void) {
      self.name = name
      self.isListed = isListed
      self.takesPrompt = takesPrompt
      self.enter = enter
    }
  }

  private let enter = TabTerminalFake.Input.key(ControlKey.enter)
  private var tabTerminals = TabTerminalsFake()
  private var session: SessionController!

  override func setUpWithError() throws {
    try super.setUpWithError()
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
    tabTerminals = TabTerminalsFake()
  }

  override func tearDown() {
    session.finalizeHarnessForTermination()
    session = nil
    super.tearDown()
  }

  private func start(agents: [String] = ["claude", "codex", "agy"]) throws {
    var global = SettingsLayer()
    for agent in agents {
      global[try XCTUnwrap(SettingKeys.agentLaunchCommand(for: agent))] = agent
    }
    SettingsPersistence.saveGlobal(global)
    let dormant = ["claude", "codex", "agy"].enumerated().map { index, agent in
      TabState.terminal(
        cwd: "/usr", agent: AgentSession(command: agent, sessionId: "s-\(index + 2)"),
        id: index + 2)
    }
    XCTAssertTrue(
      WorkspacePersistence.save(
        WorkspacesFile(
          version: WorkspacePersistence.version, activeWorkspace: 0,
          workspaces: [
            WorkspaceState(
              name: "main", rootPath: "/tmp", activeTab: 0, tabs: [.terminal(cwd: "/tmp", id: 1)]),
            WorkspaceState(name: "other", rootPath: "/usr", activeTab: 0, tabs: dormant),
          ])))
    session = SessionController(terminals: tabTerminals)
    session.start()
  }

  private func tab(_ id: Int) throws -> WorkspaceTab {
    try XCTUnwrap(session.store.listedTab(id: id))
  }

  private func terminal(_ id: Int) throws -> TabTerminalFake {
    try XCTUnwrap(tabTerminals.made.last { $0.tabId == id })
  }

  private func send(
    _ text: String, to id: Int
  ) throws -> RemoteRequestLog.Started<SendInstructionReply> {
    try session.controlSendInstruction(
      SendInstructionRequest(tabId: id, text: text, requestId: UUID()))
  }

  private func finish(
    _ started: RemoteRequestLog.Started<SendInstructionReply>
  ) throws -> SendInstructionReply {
    try Support.awaitMain { await started.finish(.observing()) }
  }

  private func assertRefused(
    _ code: Int = -32000, _ message: String = "", file: StaticString = #filePath,
    line: UInt = #line, _ body: () throws -> Void
  ) {
    XCTAssertThrowsError(try body(), message, file: file, line: line) {
      XCTAssertEqual(($0 as? ControlError)?.code, code, message, file: file, line: line)
    }
  }

  private func assertFails(
    _ id: Int, _ reason: String, file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let started = try send("続けて", to: id)
    let reply = SendInstructionReply(outcome: .failed, message: reason)
    XCTAssertEqual(started.ifInterrupted, reply, file: file, line: line)
    XCTAssertEqual(try finish(started), reply, file: file, line: line)
  }

  private func markRead(_ id: Int, at date: Date) throws -> MarkReadReply.Outcome {
    try session.controlMarkRead(
      MarkReadRequest(tabId: id, stateChangedAt: RemoteTimestamp(date))
    ).outcome
  }

  func testAnInstructionIsTypedWhereAnAgentWaitsForTheNextOne() throws {
    try start()
    for state in ["idle", "done"] {
      setReportedState(try tab(1), state)
      XCTAssertTrue(try tab(1).acceptsInstruction, state)
      let started = try send("続けて", to: 1)
      XCTAssertEqual(started.ifInterrupted, SendInstructionReply(outcome: .sent), state)
      XCTAssertEqual(try finish(started), SendInstructionReply(outcome: .sent), state)
      XCTAssertEqual(try terminal(1).inputs, [.text("続けて"), enter], state)
      try terminal(1).discardHeldInputs()
    }
  }

  func testATerminalThatWouldTakeTheTextForSomethingElseReceivesNothing() throws {
    try start()
    let (tab, terminal) = (try tab(1), try terminal(1))
    let body = try XCTUnwrap(tab.terminalBody)
    let scenes = [
      Scene("報告が無い", isListed: false, takesPrompt: true) { clearAgentState(tab) },
      Scene("実行中", isListed: false, takesPrompt: false) { setReportedState(tab, "working") },
      Scene("待ち", isListed: false, takesPrompt: false) { setReportedState(tab, "waiting") },
      Scene("プロンプトにいる", isListed: true, takesPrompt: false) { terminal.isAtPrompt = true },
      Scene("つなぎ直し中", isListed: true, takesPrompt: false) { terminal.isCatchingUp = true },
      Scene("画面を戻す途中", isListed: true, takesPrompt: false) { terminal.passesInput = false },
      Scene("hook の報告より先に届いた実行中の通知", isListed: false, takesPrompt: false) {
        body.applyProgramStatus(ProgramStatus(state: .working, app: "claude-code"))
      },
      Scene("シェルに戻った後に開いた別のプログラム", isListed: false, takesPrompt: true) {
        body.applyCommandEnd()
      },
      Scene("claude の一覧の画面", isListed: false, takesPrompt: true) {
        body.applyProgramStatus(ProgramStatus(state: .clear))
      },
    ]
    for scene in scenes {
      (terminal.isAtPrompt, terminal.isCatchingUp, terminal.passesInput) = (false, false, true)
      clearAgentState(tab)
      setReportedState(tab, "idle")
      scene.enter()

      XCTAssertEqual(tab.acceptsInstruction, scene.isListed, scene.name)
      assertRefused(-32000, scene.name) { _ = try send("rm -rf build", to: 1) }
      XCTAssertEqual(terminal.inputs, [], scene.name)
      XCTAssertEqual(
        session.controlPromptAgent(tab: tab, terminal: body, text: "hi") == nil, scene.takesPrompt,
        scene.name)
      XCTAssertEqual(terminal.inputs, scene.takesPrompt ? [.text("hi"), enter] : [], scene.name)
      terminal.discardHeldInputs()
    }
    assertRefused(-32004) { _ = try send("続けて", to: 99) }
  }

  func testAnInstructionIsNotTypedIntoARequestThatRemainsAfterAReset() throws {
    try start()
    let (tab, terminal) = (try tab(1), try terminal(1))
    let body = try XCTUnwrap(tab.terminalBody)
    for profile in AgentCatalog.profiles {
      let (agent, app) = (profile.command, profile.programStatus.app)
      setReportedState(tab, "working", command: agent)
      body.applyProgramStatus(ProgramStatus(state: .blocked, app: app))
      tab.resetAgentState()
      XCTAssertEqual(tab.agentState, "idle", "前提: \(agent)")
      XCTAssertFalse(tab.acceptsInstruction, agent)
      assertRefused(-32000, agent) { _ = try send("続けて", to: 1) }
      XCTAssertNotNil(session.controlPromptAgent(tab: tab, terminal: body, text: "hi"), agent)
      XCTAssertEqual(terminal.inputs, [], agent)

      body.applyProgramStatus(ProgramStatus(state: .idle, app: app))
      XCTAssertTrue(tab.acceptsInstruction, agent)
      XCTAssertEqual(try finish(send("続けて", to: 1)), SendInstructionReply(outcome: .sent), agent)
      terminal.discardHeldInputs()
    }
  }

  func testAResetTabTakesInstructionsAgainOnceNoRequestIsOnItsScreen() throws {
    try start()
    let tab = try tab(1)
    let body = try XCTUnwrap(tab.terminalBody)
    let notice = { body.applyProgramStatus(ProgramStatus(state: $0, app: "claude-code")) }
    setReportedState(tab, "waiting")
    tab.resetAgentState()
    XCTAssertTrue(tab.acceptsInstruction, "端末へ通知しない claude")

    notice(.idle)
    setReportedState(tab, "waiting")
    tab.resetAgentState()
    XCTAssertTrue(tab.acceptsInstruction, "入力欄にいる claude に、終わった待ちの報告だけが残っていた")

    let restarts: [(String, () -> Void)] = [
      ("確認の画面で強制終了した claude を起動し直した", { notice(.idle) }),
      ("端末ホストが止まり、シェルを起こし直した", { _ = tab.returnToDormant(with: TabTerminalFake()) }),
    ]
    for (scene, restart) in restarts {
      notice(.blocked)
      tab.resetAgentState()
      XCTAssertFalse(tab.acceptsInstruction, "前提: \(scene)")
      restart()
      setReportedState(tab, "idle")
      XCTAssertTrue(tab.acceptsInstruction, scene)
    }
  }

  func testADormantAgentResumesWithTheInstructionWithoutChangingTheSelection() throws {
    try start()
    let selected = session.workspaces.map { session.store.screen.selectedTab(in: $0)?.id }
    for (id, resumed) in [
      (2, "claude \"$@\"' _ --resume s-2 -- '続けて'"), (3, "codex \"$@\"' _ resume s-3 -- '続けて'"),
      (4, "agy \"$@\"' _ --conversation s-4 -i '続けて'"),
    ] {
      let tab = try tab(id)
      XCTAssertTrue(tab.acceptsInstruction, resumed)
      let started = try send("続けて", to: id)

      XCTAssertEqual(started.ifInterrupted, SendInstructionReply(outcome: .unknown))
      XCTAssertEqual(
        try terminal(id).launches.map(\.command), ["/bin/sh -c -- '" + resumed])
      XCTAssertFalse(tab.acceptsInstruction, "\(resumed): 起動の途中")
      assertRefused(-32000, "起動の途中") { _ = try send("もう 1 つ", to: id) }
      XCTAssertEqual(session.activeWorkspace, 0)
      XCTAssertEqual(
        session.workspaces.map { session.store.screen.selectedTab(in: $0)?.id }, selected)
      setReportedState(
        tab, "working", command: try XCTUnwrap(tab.agentName), sessionId: "s-\(id)")
      XCTAssertEqual(try finish(started), SendInstructionReply(outcome: .sent))
      XCTAssertEqual(try terminal(id).inputs, [])
    }
  }

  func testAnAgentThatEndsWhileResumingGivesTheReason() throws {
    try start()
    let started = try send("続けて", to: 2)
    try terminal(2).onEvent?(.exitedStayingOpen)
    XCTAssertEqual(
      try finish(started),
      SendInstructionReply(outcome: .failed, message: "エージェントが起動の直後に終了しました。"))
  }

  func testAnAgentThatCannotBeResumedStaysDormant() throws {
    try start(agents: ["claude"])
    assertRefused(-32000, "検出の途中") { _ = try send("続けて", to: 3) }
    pumpMain(until: { session.agentLauncher.hasResolvedCatalog }, "検出が終わらない")
    try assertFails(3, "このエージェントは、この workspace では使えません。")
    tabTerminals.isUnavailable = true
    try assertFails(2, "端末を開けません。Mac で Orbe の端末の状態を確認してください。")
    tabTerminals.isUnavailable = false
    session.beginTerminationGuard()
    assertRefused(-32000, "終了の途中") { _ = try send("続けて", to: 2) }
    for id in [2, 3] {
      XCTAssertTrue(try tab(id).isDormant)
      XCTAssertEqual(try terminal(id).launches.count, 0)
    }
  }

  func testOnlyTheCompletionThatWasSeenIsMarkedAsRead() throws {
    try start()
    let tab = try tab(1)
    let (first, second) = (Date(timeIntervalSince1970: 100.1234), Date(timeIntervalSince1970: 200))
    XCTAssertEqual(try markRead(1, at: first), .superseded, "報告が無い")
    setReportedState(tab, "done", at: first)
    setReportedState(tab, "working", at: first)
    XCTAssertEqual(try markRead(1, at: first), .superseded, "次のターンが始まっている")
    setReportedState(tab, "done", at: second)
    XCTAssertEqual(try markRead(1, at: first), .superseded, "後から届いた完了")
    XCTAssertEqual(tab.agentState, "done")

    XCTAssertEqual(try markRead(1, at: second), .read)
    XCTAssertEqual(tab.agentState, "idle")
    XCTAssertEqual(tab.agentStatus?.stateChangedAt, second)
    XCTAssertEqual(try markRead(1, at: second), .read, "同じ完了をもう一度")
    assertRefused(-32004) { _ = try markRead(99, at: second) }
  }

  func testWhetherATabAcceptsInstructionsIsFollowed() throws {
    try start()
    let wire = ControlWire(target: nil)
    ControlServer.shared.target = session
    defer { wire.teardown() }
    let receiver = try RemoteStateReceiver(sharingServerWith: wire)
    defer { receiver.close() }
    let accepts = { receiver.tab(1)?.acceptsInstruction }
    XCTAssertEqual(accepts(), false)
    XCTAssertEqual(receiver.tab(2)?.acceptsInstruction, true, "休眠中のエージェント")

    let tab = try tab(1)
    for (state, accepted) in [("done", true), ("working", false), ("idle", true)] {
      try receiver.assertFollows(state) { setReportedState(tab, state) }
      XCTAssertEqual(accepts(), accepted, state)
    }
    for (state, accepted) in [(ProgramStatus.State.working, false), (.idle, true)] {
      try receiver.assertFollows("状態の変わらない \(state) の通知") {
        tab.terminalBody?.applyProgramStatus(ProgramStatus(state: state, app: "claude-code"))
      }
      XCTAssertEqual(accepts(), accepted, "\(state)")
      XCTAssertEqual(receiver.tab(1)?.agentState, "idle", "\(state)")
    }
    try receiver.assertFollows("シェルに戻る") { tab.terminalBody?.applyCommandEnd() }
    XCTAssertEqual(accepts(), false)
    XCTAssertEqual(receiver.tab(1)?.agentState, "idle")
    try receiver.assertFollows("入力欄に戻る") {
      tab.terminalBody?.applyProgramStatus(ProgramStatus(state: .idle, app: "claude-code"))
    }
    XCTAssertEqual(accepts(), true)
  }
}
