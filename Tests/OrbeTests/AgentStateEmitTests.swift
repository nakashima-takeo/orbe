import XCTest

@testable import Orbe

final class AgentStateEmitTests: OrbeTestCase {
  private var wire: ControlWire?

  override func tearDown() {
    wire?.teardown()
    wire = nil
    super.tearDown()
  }

  private let resume: WorkspaceTab.ResumeSpawn = { _, _ in ("claude --resume x", [:]) }
  private let noResume: WorkspaceTab.ResumeSpawn = { _, _ in nil }

  private func armAgentStateWait(id: Int, tabId: Int? = nil) -> ControlWire {
    let w = wire ?? ControlWire(target: nil)
    wire = w
    var params: [String: Any] = ["kinds": ["agent_state"]]
    if let tabId { params["tabId"] = tabId }
    w.send(["jsonrpc": "2.0", "id": id, "method": "wait_for_event", "params": params])
    w.barrier()
    return w
  }

  private func stateEvent(_ response: [String: Any]?) -> [String: Any]? {
    (response?["result"] as? [String: Any])?["event"] as? [String: Any]
  }

  private let ticket = AgentSession(command: "claude", sessionId: "resume-1")

  func testRestoreAndTicketConsumptionEmitNothing() throws {
    let w = armAgentStateWait(id: 1)

    let dormant = WorkspaceTab.alone(
      restoring: TabState(cwd: "/w", agent: ticket, explicitTitle: nil), resumeSpawn: resume
    ).emitsToControlAPI()
    dormant.recordMaterializationStarted()
    let plain = WorkspaceTab.alone(
      restoring: TabState(cwd: "/w", agent: nil, explicitTitle: nil), resumeSpawn: resume
    ).emitsToControlAPI()
    plain.recordMaterializationStarted()

    w.barrier()
    XCTAssertEqual(
      dormant.terminalBody!.agentSlot, .live(session: ticket, report: nil),
      "前提: チケットは消費されて live へ移っている")
    XCTAssertEqual(plain.terminalBody!.agentSlot, .none, "前提: 素のタブは消費を素通りする")
  }

  func testUnresolvableTicketConsumptionEmitsNothing() throws {
    let w = armAgentStateWait(id: 1)

    let tab = WorkspaceTab.alone(
      restoring: TabState(
        cwd: "/w", agent: AgentSession(command: "unknown", sessionId: "x"), explicitTitle: nil),
      resumeSpawn: noResume
    ).emitsToControlAPI()
    tab.recordMaterializationStarted()

    w.barrier()
    XCTAssertEqual(tab.terminalBody!.agentSlot, .none, "前提: 素シェルへ落ちている")
  }

  func testConsumeDoneStateEmitsIdle() throws {
    let tab = WorkspaceTab.alone(cwd: "/tmp").emitsToControlAPI()
    setReportedState(tab, "done")
    let w = armAgentStateWait(id: 1, tabId: tab.id)

    tab.consumeDoneState()

    let event = try XCTUnwrap(stateEvent(w.nextResponse()))
    XCTAssertEqual(event["kind"] as? String, "agent_state")
    XCTAssertEqual(event["tabId"] as? Int, tab.id)
    XCTAssertEqual(event["value"] as? String, "idle")
  }

  func testConsumeDoneStateEmitsNothingWithoutADoneState() throws {
    let waiting = WorkspaceTab.alone(cwd: "/tmp").emitsToControlAPI()
    setReportedState(waiting, "waiting")
    let unreported = liveUnreportedTab(session: ticket).emitsToControlAPI()
    let plain = WorkspaceTab.alone(cwd: "/tmp").emitsToControlAPI()
    let w = armAgentStateWait(id: 1)

    for tab in [waiting, unreported, plain] { tab.consumeDoneState() }

    w.barrier()
  }

  func testResetAgentStatesEmitsIdle() throws {
    let tab = WorkspaceTab.alone(cwd: "/tmp").emitsToControlAPI()
    setReportedState(tab, "waiting")
    let w = armAgentStateWait(id: 1, tabId: tab.id)

    tab.resetAgentState()

    let event = try XCTUnwrap(stateEvent(w.nextResponse()))
    XCTAssertEqual(event["kind"] as? String, "agent_state")
    XCTAssertEqual(event["tabId"] as? Int, tab.id)
    XCTAssertEqual(event["value"] as? String, "idle")
  }

  func testResetAgentStatesEmitsNothingWithoutAResettableState() throws {
    let idle = WorkspaceTab.alone(cwd: "/tmp").emitsToControlAPI()
    setReportedState(idle, "idle")
    let unreported = liveUnreportedTab(session: ticket).emitsToControlAPI()
    let plain = WorkspaceTab.alone(cwd: "/tmp").emitsToControlAPI()
    let w = armAgentStateWait(id: 1)

    for tab in [idle, unreported, plain] { tab.resetAgentState() }

    w.barrier()
  }
}
