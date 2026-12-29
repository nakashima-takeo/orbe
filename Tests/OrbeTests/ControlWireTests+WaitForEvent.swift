import Foundation
import XCTest

@testable import Orbe

extension ControlWireTests {

  private func armWait(_ wire: ControlWire, id: Int, params: [String: Any] = [:]) {
    wire.send(["jsonrpc": "2.0", "id": id, "method": "wait_for_event", "params": params])
    wire.barrier()
  }

  private func event(_ response: [String: Any]?) -> [String: Any]? {
    (response?["result"] as? [String: Any])?["event"] as? [String: Any]
  }

  func testKindFilterWakesOnEachKind() {
    let wire = startWire(target: FakeControlTarget())
    var id = 0

    let cases: [(kind: String, event: ControlEvent)] = [
      ("agent_state", .agentState(tabId: 8101, state: "v", message: nil, sessionId: nil)),
      ("title", .title(tabId: 8102, title: "v")),
      ("pwd", .pwd(tabId: 8103, path: "v")),
      ("tab_closed", .tabClosed(tabId: 8104)),
    ]
    for (kind, event) in cases {
      id += 1
      armWait(wire, id: id, params: ["kinds": [kind]])
      ControlServer.shared.emit(event)

      let response = wire.nextResponse()
      XCTAssertEqual(response?["id"] as? Int, id, "kind \(kind) の待機が起きる")
      XCTAssertEqual(self.event(response)?["kind"] as? String, kind, "起きたイベントの kind がそのまま返る")
    }
  }

  func testKindFilterIgnoresOtherKinds() {
    let wire = startWire(target: FakeControlTarget())
    armWait(wire, id: 1, params: ["kinds": ["agent_state"]])

    ControlServer.shared.emit(.title(tabId: 8001, title: "t"))
    ControlServer.shared.emit(.pwd(tabId: 8001, path: "/tmp"))

    wire.barrier()
  }

  func testEventPayloadCarriesKindTabIdAndValue() {
    let wire = startWire(target: FakeControlTarget())
    armWait(wire, id: 1)

    ControlServer.shared.emit(.title(tabId: 8004, title: "zsh"))
    let payload = event(wire.nextResponse())

    XCTAssertEqual(payload?["kind"] as? String, "title")
    XCTAssertEqual(payload?["tabId"] as? Int, 8004)
    XCTAssertEqual(payload?["value"] as? String, "zsh")
  }

  func testEventWithoutValueOmitsTheValueKey() {
    let wire = startWire(target: FakeControlTarget())
    armWait(wire, id: 1)

    ControlServer.shared.emit(.tabClosed(tabId: 8005))
    let payload = event(wire.nextResponse())

    XCTAssertEqual(payload?["kind"] as? String, "tab_closed")
    XCTAssertNil(payload?["value"], "value 無しのイベントはキーごと落とす（null を置かない）")
  }

  func testExplicitTimeoutAnswersTimedOut() {
    let wire = startWire(target: FakeControlTarget())

    wire.send([
      "jsonrpc": "2.0", "id": 1, "method": "wait_for_event", "params": ["timeoutMs": 50],
    ])
    let response = wire.nextResponse()

    XCTAssertEqual(response?["id"] as? Int, 1, "タイムアウト応答も待機を張った id で返る")
    XCTAssertEqual(
      (response?["result"] as? [String: Any])?["timedOut"] as? Bool, true,
      "timeout 超過は timedOut:true（エラーにしない）")
  }

  func testInvalidParamsAreRejectedBeforeArmingAWait() {
    let wire = startWire(target: FakeControlTarget())
    var id = 0

    let bad: [[String: Any]] = [
      ["kinds": ["nosuch"]], ["kinds": ["agent_state", "nosuch"]],
      ["kinds": "agent_state"], ["kinds": [1, 2]], ["kinds": [String]()],
      ["tabId": "8001"],
      ["timeoutMs": 0], ["timeoutMs": -1], ["timeoutMs": 86_400_001], ["timeoutMs": "300"],
      ["after": "3"], ["after": -1], ["value": 42],
    ]
    for params in bad {
      id += 1
      XCTAssertEqual(
        errorCode(wire.request(id: id, method: "wait_for_event", params: params)), -32602,
        "\(params) は -32602")
    }

    ControlServer.shared.emit(
      .agentState(tabId: 8001, state: "done", message: nil, sessionId: nil))
    ControlServer.shared.emit(.pwd(tabId: 8001, path: "/x"))
    wire.barrier()
  }

  func testTwoWaitsOnOneConnectionAnswerByTheirOwnIds() {
    let wire = startWire(target: FakeControlTarget())
    armWait(wire, id: 1, params: ["tabId": 8006])
    armWait(wire, id: 2, params: ["tabId": 8016])

    ControlServer.shared.emit(
      .agentState(tabId: 8016, state: "done", message: nil, sessionId: nil))
    XCTAssertEqual(wire.nextResponse()?["id"] as? Int, 2, "2 件目の待機が自分の id で起きる")

    ControlServer.shared.emit(
      .agentState(tabId: 8006, state: "done", message: nil, sessionId: nil))
    XCTAssertEqual(wire.nextResponse()?["id"] as? Int, 1, "1 件目は 2 件目に壊されず生きている")
  }

  func testWaitIsClearedAfterResponding() {
    let wire = startWire(target: FakeControlTarget())
    armWait(wire, id: 1)
    ControlServer.shared.emit(.pwd(tabId: 8007, path: "/a"))
    XCTAssertEqual(wire.nextResponse()?["id"] as? Int, 1)

    armWait(wire, id: 2)

    ControlServer.shared.emit(.pwd(tabId: 8008, path: "/b"))
    let response = wire.nextResponse()

    XCTAssertEqual(response?["id"] as? Int, 2, "解けた待機の後は次の待機が普通に働く")
    XCTAssertEqual(event(response)?["tabId"] as? Int, 8008)
    wire.barrier()
  }
}
