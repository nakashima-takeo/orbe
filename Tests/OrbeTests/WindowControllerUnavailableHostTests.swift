import OrbePaths
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class WindowControllerUnavailableHostTests: OrbeTestCase {
  private let sessionIds = ["s-1", "s-2"]

  private func open(
    answerLimit: Duration = .seconds(10)
  ) throws -> (wc: WindowController, terminals: HostTerminals) {
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "front", rootPath: "/tmp", activeTab: 0,
          tabs: sessionIds.map {
            .terminal(cwd: "/tmp", agent: AgentSession(command: "claude", sessionId: $0))
          })
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    let paths = TerminalHostPaths(stateDirectory: TestScratch.caseDir)
    let launch: TerminalHostLink.Launch = { _ throws(TerminalHostLink.ConnectFailure) in
      throw .notBundled
    }
    let link = TerminalHostLink(paths, answerLimit: answerLimit, launch: launch)
    let terminals = HostTerminals(paths, link: link)
    let wc = WindowController(window: OrbeWindowFake(), terminals: terminals)
    _ = try wc.controlConfigSet(
      key: "agent-command-claude", value: "/bin/cat", scope: "global", workspaceId: nil
    ).get()
    return (wc, terminals)
  }

  private func fakeHost() throws -> FakeTerminalHost {
    let host = try FakeTerminalHost()
    addTeardownBlock { host.stop() }
    return host
  }

  private func assertConversationsAreDormant(
    _ wc: WindowController, _ status: TerminalStatus, line: UInt = #line
  ) throws {
    pumpMain(
      until: { wc.current.selectedTab?.terminalBody?.terminal.status == status },
      "選んでいるタブに状態の表示が出ない", line: line)
    nextTurn()
    XCTAssertEqual(wc.current.tabs.map(\.activated), [false, false], line: line)
    XCTAssertTrue(wc.flushSave(), line: line)
    XCTAssertEqual(
      WorkspacePersistence.load()?.workspaces.first?.tabs.compactMap { $0.agent?.sessionId },
      sessionIds,
      line: line)
  }

  func testConversationsStayDormantWhileTheHostCannotBeLaunched() throws {
    let (wc, terminals) = try open()
    var begun = 0
    wc.whenListed { begun += 1 }

    terminals.start()

    try assertConversationsAreDormant(wc, .hostLaunchFailed(.notBundled))
    XCTAssertEqual(wc.sessionLog.events, [])
    XCTAssertEqual(begun, 1)

    let host = try fakeHost()
    leaveAtTeardown(terminals)
    wc.current.selectedTab?.terminalBody?.terminal.recover()
    pumpMain(until: { host.terminals.count == 2 }, "つながった後に、会話を再開しない")
    XCTAssertEqual(wc.sessionLog.events.map(\.kind), [.opened, .opened])
    XCTAssertEqual(begun, 1)
  }

  func testConversationsStayDormantAfterTheHostCrashesAgain() throws {
    let host = try fakeHost()
    let (wc, terminals) = try open()
    leaveAtTeardown(terminals)
    terminals.start()
    try waitUntilRunning(2, on: host, in: terminals)
    host.crash()
    try waitUntilRunning(4, on: host, in: terminals)
    let events = wc.sessionLog.events

    host.crash()

    try assertConversationsAreDormant(wc, .hostStopped)
    XCTAssertEqual(wc.sessionLog.events, events)

    wc.current.selectedTab?.terminalBody?.terminal.recover()
    pumpMain(until: { host.terminals.count == 6 }, "開き直した後に、会話を再開しない")
  }

  func testUnansweredLaunchesReturnToDormantWhenTheHostCrashesAgain() throws {
    let host = try fakeHost()
    let (wc, terminals) = try open()
    terminals.start()
    try waitUntilRunning(2, on: host, in: terminals)
    host.crash()
    pumpMain(until: { host.terminals.count == 4 }, "開き直した端末ホストに、起動を頼む")

    host.crash()

    try assertConversationsAreDormant(wc, .hostStopped)
  }

  func testWorkWaitingForTheTabsBeginsOnceAfterAnUnresponsiveHostIsReopened() throws {
    let host = try fakeHost()
    host.answersList = false
    let (wc, terminals) = try open(answerLimit: .milliseconds(200))
    leaveAtTeardown(terminals)
    var begun = 0
    wc.whenListed { begun += 1 }
    terminals.start()
    let terminal = try XCTUnwrap(wc.current.selectedTab?.terminalBody?.terminal)
    pumpMain(
      until: { if case .notResponding = terminal.status { true } else { false } },
      "一覧に答えない端末ホストを、応答なしと表示する")
    XCTAssertEqual(begun, 0, "動いているシェルが分からないうちに始めている")

    host.answersList = true
    terminal.recover()

    pumpMain(until: { host.terminals.count == 2 }, "開き直した後に、会話を再開しない")
    pumpMain(until: { begun > 0 }, "開き直した後に始まらない")
    XCTAssertTrue(host.requests.contains(.stopHost), "応答しない端末ホストを残している")
    nextTurn()
    XCTAssertEqual(begun, 1)
  }

  private func waitUntilRunning(
    _ count: Int, on host: FakeTerminalHost, in terminals: HostTerminals
  ) throws {
    pumpMain(until: { host.terminals.count == count }, "起動を頼む")
    host.terminals.suffix(2).forEach { $0.send(.attached) }
    pumpMain(until: { terminals.terminals.allSatisfy(\.hasRunningShell) }, "起動の応答が届く")
  }
}
