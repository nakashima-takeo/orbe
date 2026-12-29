import Foundation
import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

extension JobRunnerTests {
  private var workspaceArgument: JSONValue { .string(Self.workspace.uuidString) }

  func testTheBridgeAnswersOtherCallsWhileItWaits() throws {
    openRunner()
    serveControl()
    let gate = try CommandGate()
    try register("job", steps: [Self.shell("a", gate.wait)])
    let run = try start("job")
    let target: [String: JSONValue] = ["runId": .string(run.uuidString)]
    let bridge = try startMcpSession()

    let event = try bridge.sendCall("wait_for_event", ["timeoutMs": .number(60_000)])
    let end = try bridge.sendCall("job_run_wait", target)
    pumpMain(until: { !runner.runWaiters.isEmpty }, "完了を待ち始めない")
    let shown = try bridge.call("job_run_get", target).json()
    XCTAssertEqual(shown["run"]?["status"], .string("running"))
    XCTAssertFalse(try bridge.call("job_cancel", target).isError)

    let ended = try bridge.awaitReply(to: end).json()
    XCTAssertEqual(ended["run"]?["status"], .string("cancelled"))
    XCTAssertFalse(bridge.hasResult(of: event))
  }

  func testAWaitIsAnsweredEvenAfterTheInputEnds() throws {
    openRunner()
    serveControl()
    let gate = try CommandGate()
    try register("job", steps: [Self.shell("a", gate.wait)])
    let run = try start("job")
    let bridge = try startMcpSession()
    let end = try bridge.sendCall("job_run_wait", ["runId": .string(run.uuidString)])
    pumpMain(until: { !runner.runWaiters.isEmpty }, "完了を待ち始めない")

    try bridge.endInput()
    try gate.open()

    let ended = try bridge.awaitReply(to: end).json()
    XCTAssertEqual(ended["run"]?["status"], .string("succeeded"))
    XCTAssertEqual(bridge.awaitExit(), 0)
  }

  func testDecimalsPassThroughTheBridgeUnchanged() throws {
    openRunner()
    serveControl()
    let bridge = try startMcpSession()
    let definition = try JSONValue(
      json: Data(
        """
        {"id": "job", "params": {"rate": {"type": "number", "default": 0.1}},
         "steps": [{"id": "a", "kind": "command", "shell": "echo $RATE",
                    "env": {"RATE": "{{params.rate}}"}}]}
        """.utf8))
    let price = try JSONValue(json: Data("9136.7".utf8))
    let job: [String: JSONValue] = ["workspaceId": workspaceArgument, "jobId": .string("job")]

    let registered = try bridge.call(
      "job_set", ["workspaceId": workspaceArgument, "definition": definition])
    XCTAssertFalse(registered.isError, registered.text)
    XCTAssertEqual(try bridge.call("job_get", job).json()["definition"], definition)

    let started = try bridge.call(
      "job_start", job.merging(["params": .object(["rate": price])]) { $1 }
    ).json()
    let run = try XCTUnwrap(started["runId"])
    let ended = try bridge.call("job_run_wait", ["runId": run]).json()
    XCTAssertEqual(ended["run"]?["params"]?["rate"], price)
    let log = try bridge.call("job_run_log", ["runId": run]).json()
    guard case .array(let attempts)? = log["attempts"] else { return XCTFail("\(log)") }
    XCTAssertEqual(attempts.map { $0["json"] }, [price])
  }

  func testEveryDefinitionErrorComesBackWithItsPlace() throws {
    openRunner()
    serveControl()
    let bridge = try startMcpSession()
    let definition = try JSONValue(
      json: Data(
        """
        {"id": "job", "steps": [{"id": "a", "kind": "command", "shell": "true", "run": "ls"},
                                {"id": "b", "kind": "harness", "prompt": "x", "cli": "gemini"}]}
        """.utf8))

    let refused = try bridge.call(
      "job_set", ["workspaceId": workspaceArgument, "definition": definition])

    XCTAssertTrue(refused.isError)
    XCTAssertTrue(refused.text.contains("steps[0].run: unknown field (accepted: "), refused.text)
    XCTAssertTrue(refused.text.contains("steps[1].cli: unknown value \"gemini\""), refused.text)
    XCTAssertEqual(try runner.store.jobs().count, 0)
  }

  func testArgumentsNestedToTheLimitPassAndDeeperOnesAreExplained() throws {
    openRunner()
    serveControl()
    try register("job", ["triggers": [Self.event()]], steps: [Self.shell("a", "true")])
    let bridge = try startMcpSession()
    func emit(nested levels: Int) throws -> McpSession.Reply {
      let payload = (0..<levels).reduce(JSONValue.null) { inner, _ in .array([inner]) }
      return try bridge.call(
        "job_emit",
        ["workspaceId": workspaceArgument, "event": .string("pushed"), "payload": payload])
    }

    XCTAssertFalse(try emit(nested: 64).isError)
    for levels in [65, 200] {
      let refused = try emit(nested: levels)
      XCTAssertTrue(refused.isError, "\(levels)")
      XCTAssertTrue(refused.text.contains("nested more than 64 levels"), refused.text)
    }
  }

  func testTheActionChoicesOfTheToolsAreTheOnesControlAccepts() throws {
    openRunner()
    serveControl()
    let bridge = try startMcpSession()
    let targets: [String: JSONValue] = [
      "workspaceId": workspaceArgument, "jobId": .string("none"), "triggerId": .string("none"),
      "scheduledAt": .string("2126-01-01T00:00:00Z"), "runId": .string(UUID().uuidString),
      "stepId": .string("none"),
    ]
    var checked: [String] = []
    for tool in ControlProcess.mcpToolsList() {
      let schema = tool["inputSchema"] as? [String: Any]
      let properties = schema?["properties"] as? [String: [String: Any]] ?? [:]
      guard let choices = properties["action"]?["enum"] as? [String] else { continue }
      let name = try XCTUnwrap(tool["name"] as? String)
      checked.append(name)
      func refusal(of action: String) throws -> String? {
        let arguments = targets.filter { properties[$0.key] != nil }
          .merging(["action": .string(action)]) { $1 }
        let text = try bridge.call(name, arguments).text
        let start = "invalid action: pass "
        return text.hasPrefix(start) ? String(text.dropFirst(start.count)) : nil
      }

      for choice in choices { XCTAssertNil(try refusal(of: choice), "\(name) \(choice)") }
      let accepted = try XCTUnwrap(refusal(of: "unknown"), name)
      XCTAssertEqual(
        accepted.replacingOccurrences(of: "or ", with: "").components(separatedBy: ", "), choices)
    }
    XCTAssertEqual(checked, ["job_operate", "job_plan_operate", "job_step_operate"])
  }
}
