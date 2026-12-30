import OrbeTestSupport
import XCTest

@testable import Orbe

extension WindowControllerTerminalReplacementTests {
  func testAReopenedTabKeepsItsConversationNameAndLosesItsProgramsTitle() throws {
    let wc = try restore(tabCounts: [2])
    _ = try wc.controlConfigSet(
      key: "agent-command-claude", value: "custom-claude", scope: "global", workspaceId: nil
    ).get()
    wc.sessionTitleTracker?.stop()
    pumpMain(until: { terminals.allSatisfy(\.isInWindow) }, "前提: どのタブの画面もウィンドウに載っている")
    let (agent, shell) = (wc.current.tabs[0], wc.current.tabs[1])
    setReportedState(agent, "working", sessionId: "s-1")
    agent.terminalBody!.applySessionTitle(
      .found("会話名"), for: try XCTUnwrap(agent.terminalBody?.agentSlot.identity))
    for tab in [agent, shell] { tab.report(.title("make")) }
    let wire = connect(to: wc)
    defer { wire.teardown() }
    let listed = wire.request(id: 1, method: "list_workspaces")
    let before = try XCTUnwrap((listed?["result"] as? [String: Any])?["seq"])

    lose(terminals)

    XCTAssertEqual([agent, shell].map { $0.displayTitle(workspaceRoot: "/tmp") }, ["会話名", "tmp"])
    let response = wire.request(
      id: 2, method: "wait_for_event",
      params: ["kinds": ["title"], "after": before, "timeoutMs": 1000])
    let event = (response?["result"] as? [String: Any])?["event"] as? [String: Any]
    XCTAssertEqual(event?["tabId"] as? Int, shell.id)
    XCTAssertEqual(event?["value"] as? String, "tmp")
  }
}
