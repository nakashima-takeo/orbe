import OrbeTerminalWire
import XCTest

@testable import Orbe

extension WindowControllerReconnectTests {
  func testATurnUnderwayStaysWorkingAfterReopeningUntilClaudeSaysItIsDone() throws {
    let before = try open([.terminal(cwd: "/tmp", id: 1)])
    tabTerminals.finishListing()
    let reply = AgentMessage(text: "応答", source: "tool")

    try body(of: before).applyProgramStatus(status(.working))
    XCTAssertEqual(KeptTab(terminal(1)?.kept).run?.phase, .working, "会話が始まる前でも預ける")
    try body(of: before).applyReport(AgentHookReport(agent: "claude", state: "working"))
    let kept = KeptTab(terminal(1)?.kept)

    let wc = try open([.terminal(cwd: "/tmp", id: 1)])
    tabTerminals.finishListing([try running(1, kept: kept)])
    let tab = try body(of: wc)
    tab.applyReport(AgentHookReport(agent: "claude", state: "done", message: reply))
    XCTAssertEqual(tab.agentState, "working")
    tab.applyProgramStatus(status(.done))
    XCTAssertEqual(tab.agentState, "done")
    XCTAssertEqual(tab.agentReport?.message, .text(reply))
  }

  private func status(_ state: ProgramStatus.State) -> ProgramStatus {
    ProgramStatus(state: state, app: "claude-code")
  }

  private func body(of wc: WindowController) throws -> TerminalTabBody {
    try XCTUnwrap(wc.session.controlResolveTab(1)?.terminalBody)
  }
}
