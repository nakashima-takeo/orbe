import Foundation
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension RemoteConnectionTests {
  private func startRequest(prompt: String = "直して") -> StartConversationRequest {
    StartConversationRequest(
      workspaceId: FakeControlTarget.workspaceId, agent: "claude", prompt: prompt, requestId: UUID()
    )
  }

  func testADeviceReadsTheAgentsItCanStart() throws {
    let mac = makeMac()
    mac.target.startOptions = StartOptions(agents: [
      .init(id: "claude", isDefault: false), .init(id: "harness", isDefault: true),
    ])
    let wire = try mac.signIn(mac.register())
    let request = StartOptionsRequest(workspaceId: FakeControlTarget.workspaceId)
    var result = try XCTUnwrap(
      wire.call("list_start_options", request)["result"] as? [String: Any])
    XCTAssertNotNil(result.removeValue(forKey: "seq"))
    XCTAssertEqual(
      result as NSDictionary,
      ["agents": [["id": "claude", "isDefault": false], ["id": "harness", "isDefault": true]]])

    mac.target.domainFailure = ControlError(code: -32004, message: "workspace not found")
    try wire.refuses("list_start_options", request, with: -32004)
    try wire.refuses("start_conversation", startRequest(), with: -32004)
  }

  func testADeviceReadsTheSourcesAndStartsFromOne() throws {
    let mac = makeMac()
    mac.target.startSources = StartSources(
      newBranch: .init(id: "new"),
      branches: .init(items: [.init(id: "branch:feat", title: "feat", hasWorktree: true)]),
      issues: .init(message: "gh が見つかりません"),
      pullRequests: .init(items: [
        .init(id: "pr:34", number: 34, title: "直す", hasWorktree: false, prompt: "PR #34 です")
      ]))
    let wire = try mac.signIn(mac.register())
    let workspaceId = FakeControlTarget.workspaceId
    var result = try XCTUnwrap(
      wire.call("list_start_sources", StartSourcesRequest(workspaceId: workspaceId))["result"]
        as? [String: Any])
    XCTAssertNotNil(result.removeValue(forKey: "seq"))
    XCTAssertEqual(
      result as NSDictionary,
      [
        "newBranch": ["id": "new"],
        "branches": ["items": [["id": "branch:feat", "title": "feat", "hasWorktree": true]]],
        "issues": ["items": [Any](), "message": "gh が見つかりません"],
        "pullRequests": [
          "items": [
            [
              "id": "pr:34", "number": 34, "title": "直す", "hasWorktree": false,
              "prompt": "PR #34 です",
            ]
          ]
        ],
      ])
    let local = StartSourcesRequest(workspaceId: workspaceId, refresh: false)
    try wire.accepts("list_start_sources", local)
    XCTAssertEqual(
      mac.target.startSourcesRequests, [StartSourcesRequest(workspaceId: workspaceId), local])
    try wire.refuses(
      "list_start_sources", ["workspaceId": workspaceId.uuidString, "refresh": "no"], with: -32602)

    var request = startRequest()
    request.source = "branch:feat"
    try wire.accepts("start_conversation", request)
    XCTAssertEqual(mac.target.startRequests, [request])

    mac.target.domainFailure = ControlError(code: -32004, message: "workspace not found")
    try wire.refuses("list_start_sources", local, with: -32004)
  }

  func testAConversationGoesOnAfterADisconnectionAndIsNotStartedAgain() throws {
    let mac = makeMac()
    let gate = AsyncGate()
    mac.target.startOutcome = {
      _ = await gate.wait()
      return StartConversationReply(outcome: .notStarted, tabId: 7, message: "確認待ち")
    }
    let phone = try mac.register()
    let request = startRequest()
    let params = try XCTUnwrap(
      JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
    let first = try mac.signIn(phone)
    first.send(["id": 1, "method": "start_conversation", "params": params])
    pumpMain(until: { gate.hasEntered }, "始まらない")
    first.teardown()

    let second = try mac.signIn(phone)
    second.send(["id": 2, "method": "start_conversation", "params": params])
    second.barrier()
    gate.release()
    let result = try XCTUnwrap(second.nextResponse()?["result"] as? [String: Any])
    XCTAssertEqual(result["outcome"] as? String, "not_started")
    XCTAssertEqual(result["tabId"] as? Int, 7)
    XCTAssertEqual(result["message"] as? String, "確認待ち")
    XCTAssertFalse(gate.wasCancelled)
    XCTAssertEqual(mac.target.startRequests, [request])

    let tablet = try mac.signIn(mac.register(RemoteDevice(name: "iPad")))
    try tablet.accepts("start_conversation", request)
    XCTAssertEqual(mac.target.startRequests, [request, request], "ID はデバイスごとに見分ける")
  }

  func testARequestThatCannotBeReadStartsNothing() throws {
    let mac = makeMac()
    let wire = try mac.signIn(mac.register())
    let valid: [String: Any] = [
      "workspaceId": FakeControlTarget.workspaceId.uuidString, "agent": "claude", "prompt": "直して",
      "requestId": UUID().uuidString,
    ]
    let limit = 128 * 1024
    let changes: [([String: Any?], String)] = [
      (["cwd": "/tmp"], "unknown cwd"), (["agent": nil], "missing agent"),
      (["requestId": "1"], "invalid requestId"),
      (["prompt": " \n　"], "invalid prompt: must not be blank"),
      (
        ["prompt": String(repeating: "a", count: limit + 1)],
        "invalid prompt: must be at most \(limit) bytes"
      ),
    ]
    for (change, message) in changes {
      var params = valid
      for (key, value) in change { params[key] = value }
      let error =
        wire.request(id: 1, method: "start_conversation", params: params)?["error"]
        as? [String: Any]
      XCTAssertEqual(error?["code"] as? Int, -32602, message)
      XCTAssertEqual(error?["message"] as? String, message)
    }
    XCTAssertEqual(mac.target.startRequests, [])
    try wire.accepts(
      "start_conversation", startRequest(prompt: String(repeating: "a", count: limit)))
  }

  func testADeviceThatWasRemovedStartsNothing() throws {
    let mac = makeMac()
    let wire = try mac.signIn(mac.register())
    let start = try JSONEncoder().encode(startRequest())
    wire.sendRaw(
      Data(
        (#"{"id":1,"method":"unregister"}"# + "\n"
          + #"{"id":2,"method":"start_conversation","params":"#).utf8)
        + start + Data("}\n".utf8))
    wire.waitForDisconnect()
    nextTurn()
    XCTAssertEqual(mac.target.startRequests, [])
  }
}
