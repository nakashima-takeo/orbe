import Foundation
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension RemoteConnectionTests {
  private func error(of response: [String: Any]?) -> NSDictionary? {
    response?["error"] as? NSDictionary
  }

  func testAnInstructionGoesOnAfterADisconnectionAndIsNotSentAgain() throws {
    let mac = makeMac()
    let gate = AsyncGate()
    mac.target.instructionOutcome = {
      _ = await gate.wait()
      return SendInstructionReply(outcome: .notStarted, message: "再開の途中")
    }
    let phone = try mac.register()
    let request = SendInstructionRequest(
      tabId: 7, text: "続けて", requestId: UUID(), queue: true)
    let params = try XCTUnwrap(
      JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
    let first = try mac.signIn(phone)
    first.send(["id": 1, "method": "send_instruction", "params": params])
    pumpMain(until: { gate.hasEntered }, "送られない")
    first.teardown()

    let second = try mac.signIn(phone)
    second.send(["id": 2, "method": "send_instruction", "params": params])
    second.barrier()
    gate.release()
    var result = try XCTUnwrap(second.nextResponse()?["result"] as? [String: Any])
    XCTAssertNotNil(result.removeValue(forKey: "seq"))
    XCTAssertEqual(result as NSDictionary, ["outcome": "not_started", "message": "再開の途中"])
    XCTAssertEqual(mac.target.instructions, [request])

    let reused = StartConversationRequest(
      workspaceId: FakeControlTarget.workspaceId, agent: "claude", prompt: "直して",
      requestId: request.requestId)
    try second.refuses("start_conversation", reused, with: -32602)
    XCTAssertEqual(mac.target.startRequests, [], "別の動詞で使った ID では始めない")
  }

  func testACancellationSentAgainGetsTheSameResult() throws {
    let mac = makeMac()
    let wire = try mac.signIn(mac.register())
    let request = CancelInstructionRequest(tabId: 7, instructionId: UUID(), requestId: UUID())
    mac.target.domainFailure = ControlError(code: -32004, message: "tab not found")
    try wire.refuses("cancel_instruction", request, with: -32004)
    mac.target.domainFailure = nil
    mac.target.cancellations = []
    let again = CancelInstructionRequest(
      tabId: 7, instructionId: request.instructionId, requestId: UUID())
    for (request, outcome) in [
      (request, "cancelled"), (request, "cancelled"), (again, "not_found"),
    ] {
      let result = try wire.call("cancel_instruction", request)["result"] as? [String: Any]
      XCTAssertEqual(result?["outcome"] as? String, outcome)
    }
    XCTAssertEqual(mac.target.cancellations, [request, again])
  }

  func testARefusedInstructionCanBeSentAgainWithTheSameID() throws {
    let mac = makeMac()
    let wire = try mac.signIn(mac.register())
    let request = SendInstructionRequest(tabId: 7, text: "続けて", requestId: UUID())
    mac.target.domainFailure = ControlError(code: -32000, message: "agent busy")
    try wire.refuses("send_instruction", request, with: -32000)
    mac.target.domainFailure = nil
    try wire.accepts("send_instruction", request)
    try wire.accepts("send_instruction", request)
    XCTAssertEqual(mac.target.instructions, [request, request], "受け付けた後は、同じ結果を返すだけ")
  }

  func testAnInstructionThatCannotBeReadIsNotSent() throws {
    let mac = makeMac()
    let wire = try mac.signIn(mac.register())
    let valid: [String: Any] = ["tabId": 7, "text": "続けて", "requestId": UUID().uuidString]
    let limit = 128 * 1024
    let changes: [([String: Any?], String)] = [
      (["select": true], "unknown select"), (["tabId": nil], "missing tabId"),
      (["requestId": "1"], "invalid requestId"),
      (["text": " \n　"], "invalid text: must not be blank"),
      (
        ["text": String(repeating: "a", count: limit + 1)],
        "invalid text: must be at most \(limit) bytes"
      ),
    ]
    for (change, message) in changes {
      var params = valid
      for (key, value) in change { params[key] = value }
      XCTAssertEqual(
        error(of: wire.request(id: 1, method: "send_instruction", params: params)),
        ["code": -32602, "message": message])
    }
    XCTAssertEqual(mac.target.instructions, [])
  }

  func testACompletionIsMarkedAsReadByTheTimeInTheState() throws {
    let mac = makeMac()
    let wire = try mac.signIn(mac.register())
    let request = MarkReadRequest(
      tabId: 7, stateChangedAt: RemoteTimestamp(Date(timeIntervalSince1970: 1_798_693_950.123)))
    let result = try wire.call("mark_read", request)["result"] as? [String: Any]
    XCTAssertEqual(result?["outcome"] as? String, "superseded")
    XCTAssertEqual(mac.target.readMarks, [request])

    XCTAssertEqual(
      error(
        of: wire.request(id: 1, method: "mark_read", params: ["tabId": 7, "stateChangedAt": "昨日"])),
      ["code": -32602, "message": "invalid stateChangedAt"])
    mac.target.domainFailure = ControlError(code: -32004, message: "tab not found")
    try wire.refuses("mark_read", request, with: -32004)
  }
}
