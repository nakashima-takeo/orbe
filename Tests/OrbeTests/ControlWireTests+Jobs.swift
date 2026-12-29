import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension ControlWireTests {
  private struct Rejection {
    let method: String
    let params: [String: Any]
    let code: Int
    let mentions: [String]

    init(_ method: String, _ params: [String: Any], _ code: Int, _ mentions: [String]) {
      (self.method, self.params, self.code, self.mentions) = (method, params, code, mentions)
    }
  }

  private static func job(_ id: String, _ step: [String: Any]) -> [String: Any] {
    ["id": id, "steps": [["id": "a"].merging(step) { $1 }]]
  }

  private static let command: [String: Any] = ["kind": "command", "shell": "true"]

  private static var jobRejections: [Rejection] {
    let here: [String: Any] = ["workspaceId": workspace]
    let used = here.merging(["jobId": "used"]) { $1 }
    let missing = here.merging(["jobId": "none"]) { $1 }
    func with(_ params: [String: Any]) -> [String: Any] { params.merging(here) { $1 } }
    let nested = (0..<65).reduce(0 as Any) { inner, _ in [inner] }
    return [
      Rejection(
        "job_set",
        with(["definition": ["id": "x", "steps": [["id": "a", "kind": "command"], ["id": "b"]]]]),
        -32602, ["steps[0]", "steps[1].kind"]),
      Rejection(
        "job_set", with(["definition": job("new", ["kind": "subjob", "job": "none"])]), -32602,
        ["steps[0].job"]),
      Rejection("job_resource_set", ["name": "db", "capacity": 0], -32602, ["capacity"]),
      Rejection(
        "job_dry_run", with(["definition": job("x", command), "days": 367]), -32602, ["days"]),
      Rejection("job_operate", used.merging(["action": "stop"]) { $1 }, -32602, ["action"]),
      Rejection("job_rerun", ["runId": UUID().uuidString, "stepIds": []], -32602, ["stepIds"]),
      Rejection("job_emit", with(["event": "my event"]), -32602, ["event", "letters, digits"]),
      Rejection(
        "job_emit", with(["event": "x", "payload": String(repeating: "x", count: 262_143)]),
        -32602, ["payload"]),
      Rejection("job_emit", with(["event": "x", "payload": nested]), -32602, ["payload"]),
      Rejection("job_get", missing, -32004, ["job"]),
      Rejection("job_operate", missing.merging(["action": "delete"]) { $1 }, -32004, ["job"]),
      Rejection("job_run_list", missing, -32004, ["job"]),
      Rejection(
        "job_emit", ["workspaceId": UUID().uuidString, "event": "x"], -32004, ["workspace"]),
      Rejection("calendar_list", ["calendarId": "none"], -32004, ["calendar"]),
      Rejection("calendar_delete", ["calendarId": "none"], -32004, ["calendar"]),
      Rejection("job_resource_delete", ["name": "none"], -32004, ["resource"]),
      Rejection("job_set", with(["definition": job("used", command)]), -32009, []),
      Rejection("job_resource_set", ["name": "db", "capacity": 2], -32009, []),
      Rejection(
        "job_import",
        with([
          "bundle": ["jobs": [["definition": job("used", ["kind": "command", "shell": "ls"])]]]
        ]), -32009, ["used"]),
      Rejection(
        "job_operate", used.merging(["action": "delete"]) { $1 }, -32000,
        ["caller", "steps[0].job"]),
    ]
  }

  func testJobVerbsRejectWithTheCodeThatTellsWhatToDo() throws {
    let wire = startWire(target: FakeControlTarget())
    for definition in [
      Self.job("used", Self.command), Self.job("caller", ["kind": "subjob", "job": "used"]),
    ] {
      let params: [String: Any] = ["workspaceId": Self.workspace, "definition": definition]
      XCTAssertNotNil(wire.request(id: 0, method: "job_set", params: params)?["result"])
    }
    let resource: [String: Any] = ["name": "db", "capacity": 1]
    XCTAssertNotNil(wire.request(id: 0, method: "job_resource_set", params: resource)?["result"])

    for (index, rejection) in Self.jobRejections.enumerated() {
      let label = "\(index) \(rejection.method)"
      let response = wire.request(id: index, method: rejection.method, params: rejection.params)
      let error = response?["error"] as? [String: Any]
      XCTAssertEqual(error?["code"] as? Int, rejection.code, "\(label): \(response ?? [:])")
      let message = error?["message"] as? String ?? ""
      for part in rejection.mentions {
        XCTAssertTrue(message.contains(part), "\(label): \(message)")
      }
    }
  }

  func testARunThatCannotBeReadIsRefusedWithTheReason() throws {
    try storeJobs()
    try SQLiteDatabase(url: jobsFolder().appendingPathComponent("db.sqlite"))
      .exec("UPDATE runs SET params_json = '[]'")
    let wire = startWire(target: FakeControlTarget())

    for (method, params) in jobRunRequests
    where ["job_run_get", "job_run_wait", "job_rerun"].contains(method) {
      let error = wire.request(id: 1, method: method, params: params)?["error"] as? [String: Any]
      XCTAssertEqual(error?["message"] as? String, "params are not an object", method)
    }
  }

  func testCountsAndIdentifiersAreNamedAsInTheOtherVerbs() throws {
    try storeJobs()
    let wire = startWire(target: FakeControlTarget())
    let job: [String: Any] = ["workspaceId": Self.workspace, "jobId": "job"]
    func result(_ method: String, _ params: [String: Any]) throws -> [String: Any] {
      try XCTUnwrap(
        wire.request(id: 1, method: method, params: params)?["result"] as? [String: Any])
    }

    let listed = try result("job_list", [:])["jobs"] as? [[String: Any]]
    XCTAssertEqual(listed?.first?["stoppedTriggerIds"] as? [String], [])
    XCTAssertEqual(try result("job_run_list", job)["waitingRunCount"] as? Int, 1)
    let cancelled = try result("job_operate", job.merging(["action": "cancelWaiting"]) { $1 })
    XCTAssertEqual(cancelled["cancelledRunCount"] as? Int, 1)
  }

  func testARequestAsLargeAsTheLargestResponseIsAccepted() throws {
    let wire = startWire(target: FakeControlTarget())
    let request = try JSONSerialization.data(
      withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": "list_workspaces"])

    wire.sendRaw(request + Data(repeating: 0x20, count: (8 << 20) - request.count) + [0x0A])

    XCTAssertNotNil(wire.nextResponse()?["result"])
  }
}
