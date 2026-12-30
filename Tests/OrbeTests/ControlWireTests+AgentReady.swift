import Foundation
import XCTest

@testable import Orbe

extension ControlWireTests {
  private func result(_ response: [String: Any]?) -> [String: Any]? {
    response?["result"] as? [String: Any]
  }

  private func launch(
    _ wire: ControlWire, id: Int, method: String, command: String, extra: [String: Any] = [:]
  ) {
    var params: [String: Any] = ["command": command]
    if method == "resume_agent" { params["sessionId"] = "sess-resume" }
    for (key, value) in extra { params[key] = value }
    wire.send(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
    wire.barrier()
  }

  private func idle(_ tabId: Int, sessionId: String? = nil) -> ControlEvent {
    .agentState(tabId: tabId, state: "idle", message: nil, sessionId: sessionId)
  }

  func testIdleReportingAgentWaitsForItsFirstIdleAndReturnsTheSession() {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)
    for (index, entry) in [("spawn_agent", 4344), ("resume_agent", 4347)].enumerated() {
      let id = 1 + index * 10
      launch(wire, id: id, method: entry.0, command: "claude")
      XCTAssertEqual(fake.agentSpawns.count, index + 1, "前提: \(entry.0) は起動まで済んでいる")

      ControlServer.shared.emit(
        .agentState(tabId: entry.1, state: "working", message: nil, sessionId: "s"))
      ControlServer.shared.emit(idle(entry.1 + 1, sessionId: "other"))
      ControlServer.shared.emit(.tabClosed(tabId: entry.1 + 1))
      wire.barrier()

      let before = result(wire.request(id: id + 1, method: "list_workspaces"))?["seq"] as? Int ?? -1
      ControlServer.shared.emit(idle(entry.1, sessionId: "sess-\(entry.1)"))
      let response = wire.nextResponse()
      XCTAssertEqual(response?["id"] as? Int, id, "\(entry.0) は自分の id で起きる")
      let launched = result(response)
      XCTAssertEqual(launched?["tabId"] as? Int, entry.1, "\(entry.0) の launch が載る")
      XCTAssertNotNil(launched?["tabId"] as? Int)
      XCTAssertNotNil(launched?["workspaceId"] as? String)
      XCTAssertEqual(
        (launched?["agent"] as? [String: Any])?["command"] as? String, "claude")
      XCTAssertEqual(launched?["ready"] as? Bool, true, "\(entry.0) は idle を見て ready:true")
      XCTAssertEqual(
        launched?["agentSessionId"] as? String, "sess-\(entry.1)",
        "\(entry.0) の agentSessionId は idle 報告が運んだ session id")
      let seq = launched?["seq"] as? Int ?? -1
      XCTAssertGreaterThan(seq, before, "\(entry.0) の seq はその idle イベントの seq（起動時点より後）")
      XCTAssertLessThanOrEqual(
        seq, result(wire.request(id: id + 2, method: "list_workspaces"))?["seq"] as? Int ?? -1,
        "\(entry.0) の seq は履歴の中の位置")
    }
  }

  func testIdleWithoutSessionIdOmitsAgentSessionId() {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)

    launch(wire, id: 1, method: "spawn_agent", command: "claude")
    ControlServer.shared.emit(idle(4344))
    let launched = result(wire.nextResponse())

    XCTAssertEqual(launched?["ready"] as? Bool, true, "前提: idle で起きている")
    XCTAssertNil(launched?["agentSessionId"], "session id 無しなら agentSessionId キーを落とす")
  }

  func testAgentWhoseReadinessCannotBeAwaitedReturnsAtOnceWithReadyFalse() {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)

    let launched = result(
      wire.request(id: 1, method: "spawn_agent", params: ["command": "codex"]))
    XCTAssertEqual(launched?["tabId"] as? Int, 4344, "launch が載る")
    XCTAssertEqual(launched?["ready"] as? Bool, false, "idle を待たず ready:false")
    XCTAssertNil(launched?["agentSessionId"], "agentSessionId を持たない")
    XCTAssertNil(launched?["timedOut"], "即返りは時間切れではない（timedOut を置かない）")
    XCTAssertNotNil(launched?["seq"] as? Int, "成功応答なので seq を持つ")
  }

  func testReadyTimeoutKeepsTheLaunchAndFlagsTimedOut() {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)

    let launched = result(
      wire.request(id: 1, method: "spawn_agent", params: ["command": "claude", "timeoutMs": 50]))

    XCTAssertEqual(launched?["tabId"] as? Int, 4344, "時間切れでも開いたタブの宛先を返す")
    XCTAssertEqual(launched?["ready"] as? Bool, false)
    XCTAssertEqual(launched?["timedOut"] as? Bool, true, "待たない agent と区別する印")
    XCTAssertNil(launched?["agentSessionId"])
  }

  func testLosingTheAgentWhileWaitingForReadyIsAgentExited() {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)
    let losses: [ControlEvent] = [
      .tabClosed(tabId: 4344),
      .agentState(tabId: 4344, state: nil, message: nil, sessionId: nil),
    ]
    for (index, loss) in losses.enumerated() {
      launch(wire, id: index, method: "spawn_agent", command: "claude")
      ControlServer.shared.emit(loss)
      let response = wire.nextResponse()

      XCTAssertEqual(errorCode(response), -32000, loss.kind)
      XCTAssertEqual(
        (response?["error"] as? [String: Any])?["message"] as? String, "agent exited", loss.kind)
    }
  }

  func testInvalidTimeoutIsRejectedBeforeLaunching() {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)

    let response = wire.request(
      id: 1, method: "spawn_agent", params: ["command": "codex", "timeoutMs": 0])

    XCTAssertEqual(errorCode(response), -32602)
    XCTAssertTrue(fake.agentSpawns.isEmpty, "弾いた要求はタブを開いていない")
  }
}
