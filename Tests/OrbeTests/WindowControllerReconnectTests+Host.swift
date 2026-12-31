import OrbePaths
import OrbeTerminalCore
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension WindowControllerReconnectTests {
  @MainActor
  func testATabReturnsWithTheReportsThatArrivedWhileOrbeWasAwayAndTheyAreNotRepeated() throws {
    let host = try startTerminalHost()
    let id = host.newID()

    // 1 回目は起動し、2 回目と 3 回目は、残っているシェルにつなぎ直す。
    for (index, expected) in ["working", "waiting", "waiting"].enumerated() {
      let paths = TerminalHostPaths(stateDirectory: TestScratch.caseDir)
      let link = TerminalHostLink(paths) { _ throws(TerminalHostLink.ConnectFailure) in
        throw .notBundled
      }
      let terminals = HostTerminals(paths, link: link, responseLimit: .seconds(60))
      leaveAtTeardown(terminals)
      let wc = try open([.terminal(cwd: "/tmp", id: id.rawValue)], terminals: terminals)
      defer { wc.session.finalizeHarnessForTermination() }
      let tab = try XCTUnwrap(wc.session.controlResolveTab(id.rawValue))
      var statesAtBeginning: [String?] = []
      wc.session.whenListed { statesAtBeginning.append(tab.agentState) }

      terminals.start()

      pumpMain(until: { !statesAtBeginning.isEmpty }, timeout: 60, "\(index): 待っていた作業が始まる")
      let terminal = tab.terminalBody?.terminal as? HostTerminal
      pumpMain(until: { terminal?.hasRunningShell == true }, timeout: 60, "\(index): シェルが動いている")
      if index == 0 {
        XCTAssertEqual(statesAtBeginning, [nil])
        try send("working", to: id, on: host)
        pumpMain(until: { tab.agentState == expected }, "動いている間の報告が届く")
      } else {
        XCTAssertEqual(statesAtBeginning, [expected], "\(index): 報告を反映してから、1 回だけ始める")
      }
      XCTAssertEqual(tab.terminalBody?.agentSlot.session?.sessionId, "s-1", "\(index)")

      try HarnessTestSupport.awaitResult { await terminals.leaveAll() }
      if index == 0 { try send("waiting", to: id, on: host) }
    }

    XCTAssertEqual(try host.peer().runningTerminals().filter { $0.id == id }.count, 1)
    let peer = try host.peer()
    peer.send(.open(id))
    pumpMain(
      until: { peer.messages.contains { if case .state = $0 { true } else { false } } }, "つながる")
    XCTAssertEqual(peer.reports, [], "反映した報告を、端末ホストが残している")
  }

  private func send(_ state: String, to id: TerminalID, on host: TestTerminalHost) throws {
    var report = AgentHookReport(agent: "claude", state: state, sessionId: "s-1")
    report.terminal = id
    try HostReporter.send(report.bytes, to: host.reportSocket)
  }
}
