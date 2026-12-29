import XCTest

@testable import Orbe

extension WindowControllerReportAgentTests {

  private func armAgentStateWait(_ wire: ControlWire, id: Int, tabId: Int) {
    wire.send([
      "jsonrpc": "2.0", "id": id, "method": "wait_for_event",
      "params": ["kinds": ["agent_state"], "tabId": tabId],
    ])
    wire.barrier()
  }

  private func stateEvent(_ response: [String: Any]?) -> [String: Any]? {
    (response?["result"] as? [String: Any])?["event"] as? [String: Any]
  }

  func testSameStateReportIsSilentAndTheNextRealChangeEmits() throws {
    let (wc, tab) = try makeControllerAndTab()
    let wire = ControlWire(target: nil)
    defer { wire.teardown() }
    wc.controlReportAgent(
      tab: tab, report: AgentHookReport(agent: "claude", state: "working", sessionId: "s-1"))
    armAgentStateWait(wire, id: 1, tabId: tab.id)

    wc.controlReportAgent(
      tab: tab, report: AgentHookReport(agent: "claude", state: "working", sessionId: "s-2"))
    wire.barrier()

    wc.controlReportAgent(tab: tab, report: AgentHookReport(agent: "claude", state: "waiting"))
    XCTAssertEqual(
      stateEvent(wire.nextResponse())?["value"] as? String, "waiting", "実変化では張った待機が起きる")
  }

  func testClearEmitsAnEventWithTheClearValue() throws {
    let (wc, tab) = try makeControllerAndTab()
    let wire = ControlWire(target: nil)
    defer { wire.teardown() }
    wc.controlReportAgent(tab: tab, report: AgentHookReport(agent: "claude", state: "working"))
    armAgentStateWait(wire, id: 1, tabId: tab.id)

    wc.controlReportAgent(tab: tab, report: AgentHookReport(agent: "claude", state: "clear"))

    let event = try XCTUnwrap(stateEvent(wire.nextResponse()))
    XCTAssertEqual(event["kind"] as? String, "agent_state")
    XCTAssertEqual(event["tabId"] as? Int, tab.id)
    XCTAssertEqual(event["value"] as? String, "clear", "報告の消滅は value に clear を載せる")
  }

  func testDoneOnTheVisibleTabIsEmittedBeforeItsConsumptionToIdle() throws {
    let window = OrbeWindowFake()
    let (wc, tab) = try makeControllerAndTab(window: window)
    window.isKey = true
    let wire = ControlWire(target: nil)
    defer { wire.teardown() }
    for (id, value) in [(1, "done"), (2, "idle")] {
      wire.send([
        "jsonrpc": "2.0", "id": id, "method": "wait_for_event",
        "params": ["kinds": ["agent_state"], "tabId": tab.id, "value": value],
      ])
    }
    wire.barrier()

    wc.controlReportAgent(
      tab: tab,
      report: AgentHookReport(
        agent: "claude", state: "done", sessionId: nil, message: AgentMessage(text: "d")))

    XCTAssertEqual(tab.agentState, "idle", "前提: 見ているタブの done はフォーカス消費される")
    let done = try XCTUnwrap(stateEvent(wire.nextResponse()))
    let idle = try XCTUnwrap(stateEvent(wire.nextResponse()))
    XCTAssertEqual(done["value"] as? String, "done", "消費前の done が先に流れる")
    XCTAssertEqual(idle["value"] as? String, "idle", "消費後の idle が後に流れる")
    XCTAssertLessThan(
      try XCTUnwrap(done["seq"] as? Int), try XCTUnwrap(idle["seq"] as? Int),
      "履歴は done → idle の順")
  }
}
