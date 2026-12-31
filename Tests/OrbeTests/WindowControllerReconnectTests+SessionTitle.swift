import Foundation
import OrbePaths
import OrbeTerminalCore
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension WindowControllerReconnectTests {
  func testReconnectedTabsShowTheirConversationNamesAndFollowLaterChanges() throws {
    let sessions = (1...2).map { AgentSession(command: "agy", sessionId: "ag-\($0)") }
    for session in sessions { try write("最初の会話名", as: session) }
    let wc = try open([.terminal(cwd: "/tmp", agent: sessions[0], id: 1)])

    tabTerminals.finishListing(
      try [1, 2].map { try running($0, title: "raw", agent: sessions[$0 - 1]) })

    let tabs = try [1, 2].map { try XCTUnwrap(wc.session.controlResolveTab($0)) }
    pumpMain(until: { titles(of: tabs) == ["最初の会話名", "最初の会話名"] }, "\(titles(of: tabs))")
    for session in sessions { try write("次の会話名", as: session) }
    pumpMain(until: { titles(of: tabs) == ["次の会話名", "次の会話名"] }, "\(titles(of: tabs))")
  }

  func testAReconnectedTabDropsTheNameOfAConversationThatIsNoLongerItsOwn() throws {
    let previous = AgentSession(command: "agy", sessionId: "ag-1")
    try write("前の会話名", as: previous)
    for agent in [nil, AgentSession(command: "agy", sessionId: "ag-2")] {
      let wc = try open([.terminal(cwd: "/tmp", agent: previous, id: 1)])
      let tab = try XCTUnwrap(wc.session.controlResolveTab(1))
      pumpMain(until: { titles(of: [tab]) == ["前の会話名"] }, "前提: 起動前のタブに会話名が出る")

      tabTerminals.finishListing([try running(1, title: "raw", agent: agent)])

      XCTAssertEqual(titles(of: [tab]), ["raw"], "\(String(describing: agent))")
    }
  }

  func testATitleGivenAfterAConversationEndedWhileOrbeWasClosedStays() throws {
    let ended = AgentSession(command: "claude", sessionId: "s-1")
    let wc = try open([.terminal(cwd: "/tmp", agent: ended, id: 1)])
    tabTerminals.finishListing([try running(1, title: "next", agent: ended)])
    let tab = try XCTUnwrap(wc.session.controlResolveTab(1))

    clearAgentState(tab)

    XCTAssertEqual(titles(of: [tab]), ["next"])
  }

  func testATabNeverShownIsClosedUnderItsConversationNameAndThenShowsItsFolder() throws {
    let paths = TerminalHostPaths(stateDirectory: TestScratch.caseDir)
    let listener = try UnixSocket.listen(at: paths.socket)
    defer { close(listener) }
    let link = MainActor.assumeIsolated {
      TerminalHostLink(paths) { _ throws(TerminalHostLink.ConnectFailure) in throw .notBundled }
    }
    let terminals = HostTerminals(paths, link: link, hostState: .connected)
    leaveAtTeardown(terminals)
    let session = AgentSession(command: "agy", sessionId: "ag-1")
    try write("会話名", as: session)
    let wc = try open([], terminals: terminals)
    let kept = KeptTab(tabId: 7, workspaceId: back, agent: session)
    terminals.onListed?([try running(7, kept: kept)], false)
    nextTurn()
    let host = FramedConnection(
      descriptor: try UnixSocket.accept(from: listener), receiveQueue: .main, sendQueue: .main)
    defer { host.close() }
    host.begin(onFrame: { _ in }, onClose: {})
    let tab = try XCTUnwrap(wc.session.controlResolveTab(7))

    let state = TerminalState(
      title: "/tmp/next", workingDirectory: "/tmp/next", isReadingPassword: false, isAtPrompt: false
    )
    host.send(HostMessage.attached.frames + HostMessage.state(state).frames)
    pumpMain(until: { tab.cwd == "/tmp/next" && titles(of: [tab]) == ["会話名"] }, "会話名が出る")
    host.send(HostMessage.exited(ShellExit(status: .code(0), runtime: .zero)).frames)
    pumpMain(until: { tab.terminalBody?.agentSlot == AgentSlot.none }, "シェルの終了が届く")

    XCTAssertEqual(wc.sessionLog.lastEvent(sessionId: "ag-1")?.closeTitle, "会話名")
    XCTAssertEqual(titles(of: [tab]), ["t/next"])
    XCTAssertNil(wc.surfaceView(of: tab), "表示していないタブの画面の部品を作っている")
  }

  func testATabNotYetStartedGetsItsConversationNameUnderItsNewNumber() throws {
    let late = AgentSession(command: "agy", sessionId: "ag-1")
    let early = AgentSession(command: "agy", sessionId: "ag-2")
    try write("先に読める会話名", as: early)
    let wc = try open(
      [.terminal(cwd: "/tmp", id: 5)],
      back: [
        .terminal(cwd: "/tmp", agent: late, id: 6), .terminal(cwd: "/tmp", agent: early, id: 7),
      ])
    let tabs = wc.workspaces[1].tabs
    pumpMain(until: { titles(of: tabs) == ["tmp", "先に読める会話名"] }, "前提: 前の番号での解決が終わる")
    try write("後から読める会話名", as: late)

    tabTerminals.finishListing([try running(6, kept: KeptTab(tabId: 5, workspaceId: front))])

    XCTAssertNotEqual(tabs[0].id, 6, "前提: 番号が変わる")
    pumpMain(until: { titles(of: tabs).first == "後から読める会話名" }, "\(titles(of: tabs))")
    XCTAssertFalse(tabs[0].activated)
  }

  func testClosingATabStopsWatchingTheRecordOfItsConversation() throws {
    let session = AgentSession(command: "agy", sessionId: "ag-1")
    let record = try write("会話名", as: session)
    let wc = try open([
      .terminal(cwd: "/tmp", agent: session, id: 1), .terminal(cwd: "/tmp", id: 2),
    ])
    tabTerminals.finishListing([
      try running(1, title: "raw", agent: session), try running(2),
    ])
    let tab = try XCTUnwrap(wc.session.controlResolveTab(1))
    pumpMain(until: { titles(of: [tab]) == ["会話名"] }, "前提: 会話名が出る")
    pumpMain(until: { !openDescriptors(of: record).isEmpty }, "前提: 会話の記録を監視している")

    wc.session.closeTab(tab, origin: .controlAPI)

    pumpMain(until: { openDescriptors(of: record).isEmpty }, "閉じたタブの会話の記録を監視し続けている")
  }

  func testTitleEventsContinueUnderTheNewNumberOfATab() throws {
    let wc = try open([.terminal(cwd: "/tmp", id: 5), .terminal(cwd: "/tmp", id: 6)])
    let renumbered = wc.current.tabs[1]
    tabTerminals.finishListing([
      try running(5), try running(6, kept: KeptTab(tabId: 5, workspaceId: front)),
    ])
    XCTAssertNotEqual(renumbered.id, 6, "前提: 番号が変わる")
    let wire = ControlWire(target: nil)
    ControlServer.shared.target = wc.session
    defer { wire.teardown() }
    let listed = wire.request(id: 1, method: "list_workspaces")
    let before = try XCTUnwrap((listed?["result"] as? [String: Any])?["seq"])

    renumbered.report(.title("vim"))

    let response = wire.request(
      id: 2, method: "wait_for_event",
      params: ["kinds": ["title"], "after": before, "timeoutMs": 1000])
    let event = (response?["result"] as? [String: Any])?["event"] as? [String: Any]
    XCTAssertEqual(event?["tabId"] as? Int, renumbered.id)
    XCTAssertEqual(event?["value"] as? String, "vim")
  }

  private func titles(of tabs: [WorkspaceTab]) -> [String] {
    tabs.map { $0.displayTitle(workspaceRoot: "/tmp") }
  }

  private func running(_ id: Int, title: String, agent: AgentSession?) throws -> RunningTerminal {
    RunningTerminal(
      id: TerminalID(id), title: title, workingDirectory: "/tmp",
      kept: try KeptTab(tabId: id, workspaceId: front, agent: agent).encoded())
  }

  @discardableResult
  private func write(_ title: String, as session: AgentSession) throws -> URL {
    let folder = try XCTUnwrap(AgentSessionTitleReader.rootsOverride).agyAnnotationsDir
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let record = folder.appendingPathComponent("\(try XCTUnwrap(session.sessionId)).pbtxt")
    try Data("title: \"\(title)\"\n".utf8).write(to: record, options: .atomic)
    return record
  }
}
