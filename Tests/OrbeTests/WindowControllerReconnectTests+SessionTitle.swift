import Foundation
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

    let tabs = try [1, 2].map { try XCTUnwrap(wc.controlResolveTab($0)) }
    pumpMain(until: { titles(of: tabs) == ["最初の会話名", "最初の会話名"] }, "\(titles(of: tabs))")
    for session in sessions { try write("次の会話名", as: session) }
    pumpMain(until: { titles(of: tabs) == ["次の会話名", "次の会話名"] }, "\(titles(of: tabs))")
  }

  func testAReconnectedTabDropsTheNameOfAConversationThatIsNoLongerItsOwn() throws {
    let previous = AgentSession(command: "agy", sessionId: "ag-1")
    try write("前の会話名", as: previous)
    for agent in [nil, AgentSession(command: "agy", sessionId: "ag-2")] {
      let wc = try open([.terminal(cwd: "/tmp", agent: previous, id: 1)])
      let tab = try XCTUnwrap(wc.controlResolveTab(1))
      pumpMain(until: { titles(of: [tab]) == ["前の会話名"] }, "前提: 起動前のタブに会話名が出る")

      tabTerminals.finishListing([try running(1, title: "raw", agent: agent)])

      XCTAssertEqual(titles(of: [tab]), ["raw"], "\(String(describing: agent))")
    }
  }

  func testTheTitleOfAnEndedConversationStaysAwayUntilAProgramGivesItAgain() throws {
    let before = try open([.terminal(cwd: "/tmp", id: 1)])
    tabTerminals.finishListing()
    let ended = try XCTUnwrap(before.controlResolveTab(1))
    setReportedState(ended, "working", sessionId: "s-1")
    ended.report(.title("raw"))
    clearAgentState(ended)
    let kept = try XCTUnwrap(terminal(1)?.kept)

    let wc = try open([.terminal(cwd: "/tmp", id: 1)])
    tabTerminals.finishListing([
      RunningTerminal(id: TerminalID(1), title: "raw", workingDirectory: "/tmp", kept: kept)
    ])

    let tab = try XCTUnwrap(wc.controlResolveTab(1))
    XCTAssertEqual(titles(of: [tab]), ["tmp"])
    tab.report(.title("raw"))
    XCTAssertEqual(titles(of: [tab]), ["raw"])
    XCTAssertNil(KeptTab(terminal(1)?.kept).endedTitle, "次に開き直すと、プログラムが付けたタイトルが消える")
  }

  func testTitleEventsContinueUnderTheNewNumberOfATab() throws {
    let wc = try open([.terminal(cwd: "/tmp", id: 5), .terminal(cwd: "/tmp", id: 6)])
    let renumbered = wc.current.tabs[1]
    tabTerminals.finishListing([
      try running(5), try running(6, kept: KeptTab(tabId: 5, workspaceId: front)),
    ])
    XCTAssertNotEqual(renumbered.id, 6, "前提: 番号が変わる")
    let wire = ControlWire(target: nil)
    ControlServer.shared.target = wc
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

  private func write(_ title: String, as session: AgentSession) throws {
    let folder = try XCTUnwrap(AgentSessionTitleReader.rootsOverride).agyAnnotationsDir
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data("title: \"\(title)\"\n".utf8).write(
      to: folder.appendingPathComponent("\(try XCTUnwrap(session.sessionId)).pbtxt"),
      options: .atomic)
  }
}
