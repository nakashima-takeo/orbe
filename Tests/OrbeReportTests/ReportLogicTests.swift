import OrbeAgentHook
import XCTest

@testable import orbe_report

final class ReportLogicTests: XCTestCase {

  func testDoneWithAnyRunningTaskBecomesWorking() {
    for tasks: [[String: Any]] in [
      [["id": "b1", "type": "shell", "status": "running", "command": "sleep 120"]],
      [["id": "a1", "type": "subagent", "status": "running", "agent_type": "general-purpose"]],
      [
        ["id": "b1", "type": "shell", "status": "completed"],
        ["id": "a1", "type": "subagent", "status": "running"],
      ],
    ] {
      XCTAssertEqual(
        effectiveState("done", stdin: ["session_id": "s1", "background_tasks": tasks]), "working",
        "\(tasks)")
    }
  }

  func testDoneWithoutRunningTasksStaysDone() {
    XCTAssertEqual(effectiveState("done", stdin: ["background_tasks": [[String: Any]]()]), "done")
    XCTAssertEqual(
      effectiveState(
        "done", stdin: ["background_tasks": [["id": "b1", "type": "shell", "status": "completed"]]]),
      "done")
    XCTAssertEqual(effectiveState("done", stdin: ["session_id": "s1"]), "done")
    XCTAssertEqual(effectiveState("done", stdin: nil), "done")
  }

  func testDoneWithMalformedBackgroundTasksStaysDone() {
    XCTAssertEqual(effectiveState("done", stdin: ["background_tasks": "running"]), "done")
    XCTAssertEqual(
      effectiveState("done", stdin: ["background_tasks": [["status": 1]]]), "done")
  }

  func testDoneThatIsNotFullyIdleBecomesWorking() {
    XCTAssertEqual(
      effectiveState("done", stdin: ["conversationId": "c-1", "fullyIdle": false]), "working")
  }

  func testDoneThatIsFullyIdleOrWithoutABooleanStaysDone() {
    XCTAssertEqual(effectiveState("done", stdin: ["fullyIdle": true]), "done")
    XCTAssertEqual(effectiveState("done", stdin: ["fullyIdle": "false"]), "done")
  }

  func testNonDoneStateIsUnchanged() {
    let obj: [String: Any] = [
      "background_tasks": [["id": "b1", "type": "shell", "status": "running"]],
      "fullyIdle": false,
    ]
    XCTAssertEqual(effectiveState("working", stdin: obj), "working")
    XCTAssertEqual(effectiveState("waiting", stdin: obj), "waiting")
  }

  func testEndReasonIsExtractedAndSanitized() {
    XCTAssertEqual(endReason(from: ["reason": "logout"]), "logout")
    XCTAssertEqual(endReason(from: ["reason": " \u{07}clear\u{00} \n"]), "clear")
  }

  func testEndReasonIsNilWhenAbsentOrEmpty() {
    XCTAssertNil(endReason(from: ["session_id": "s1"]))
    XCTAssertNil(endReason(from: ["reason": ""]))
    XCTAssertNil(endReason(from: ["reason": "   "]))
    XCTAssertNil(endReason(from: ["reason": 1]))
    XCTAssertNil(endReason(from: nil))
  }

  func testSessionIdFallsBackToConversationId() {
    XCTAssertEqual(sessionId(from: ["conversationId": "c1"]), "c1")
    XCTAssertEqual(
      sessionId(from: ["session_id": ""], env: ["ANTIGRAVITY_CONVERSATION_ID": "env-1"]), "env-1")
    XCTAssertEqual(
      sessionId(from: nil, env: ["ANTIGRAVITY_CONVERSATION_ID": "_agy.1"]), "_agy.1")
  }

  func testSessionIdMissingIsNil() {
    XCTAssertNil(sessionId(from: [:]))
    XCTAssertNil(sessionId(from: ["session_id": ""]))
    XCTAssertNil(sessionId(from: nil))
    XCTAssertNil(sessionId(from: nil, env: ["ANTIGRAVITY_CONVERSATION_ID": ""]))
  }

  func testSessionIdRejectsUnsafeCandidateWithoutFallingBackToLowerPrioritySource() {
    XCTAssertNil(
      sessionId(
        from: ["session_id": "--dangerously-skip-permissions", "conversationId": "valid-conv"],
        env: ["ANTIGRAVITY_CONVERSATION_ID": "valid-env"]))
    XCTAssertNil(
      sessionId(
        from: ["conversationId": "-flag"],
        env: ["ANTIGRAVITY_CONVERSATION_ID": "valid-env"]))
    XCTAssertNil(
      sessionId(from: ["session_id": "a;rm -rf /"], env: ["ANTIGRAVITY_CONVERSATION_ID": "env-1"]))
    XCTAssertNil(
      sessionId(from: nil, env: ["ANTIGRAVITY_CONVERSATION_ID": "--conversation"]))
  }

  func testSubagentBatchIsFiltered() {
    let obj: [String: Any] = [
      "session_id": "s1",
      "hook_event_name": "PostToolBatch",
      "agent_id": "a1",
      "agent_type": "general-purpose",
      "tool_calls": [["tool_name": "Bash", "tool_use_id": "toolu_1"]],
    ]
    XCTAssertTrue(isSubagentReport(obj))
  }

  func testAgySubagentWithDifferentRootConversationIdIsFiltered() {
    XCTAssertTrue(isSubagentReport(["conversationId": "c1", "rootConversationId": "p1"]))
  }

  func testAgyParentConversationMatchingRootIsNotFiltered() {
    XCTAssertFalse(isSubagentReport(["conversationId": "p1", "rootConversationId": "p1"]))
  }

  func testMainSessionAndLegacyAgyReportsAreNotFiltered() {
    XCTAssertFalse(
      isSubagentReport([
        "session_id": "s1",
        "hook_event_name": "PostToolBatch",
        "tool_calls": [["tool_name": "Bash", "tool_use_id": "toolu_1"]],
      ]))
    XCTAssertFalse(isSubagentReport(["session_id": "s1", "hook_event_name": "PermissionRequest"]))
    XCTAssertFalse(isSubagentReport(["conversationId": "c1"]))
  }

  func testAgentTypeAloneIsNotSubagent() {
    XCTAssertFalse(isSubagentReport(["session_id": "s1", "agent_type": "general-purpose"]))
  }

  func testSubagentReportMalformedIsFalse() {
    XCTAssertFalse(isSubagentReport(["agent_id": ""]))
    XCTAssertFalse(isSubagentReport(["agent_id": 1]))
    XCTAssertFalse(isSubagentReport(["rootConversationId": "p1"]))
    XCTAssertFalse(isSubagentReport(["conversationId": "", "rootConversationId": "p1"]))
    XCTAssertFalse(isSubagentReport(["conversationId": "c1", "rootConversationId": ""]))
    XCTAssertFalse(isSubagentReport(["conversationId": 1, "rootConversationId": "p1"]))
    XCTAssertFalse(isSubagentReport(["conversationId": "c1", "rootConversationId": NSNull()]))
    XCTAssertFalse(isSubagentReport([:]))
    XCTAssertFalse(isSubagentReport(nil))
  }

  private func isNonInteractiveClaude(entrypoint: String?, attended: String?) -> Bool {
    var env: [String: String] = [:]
    env["CLAUDE_CODE_ENTRYPOINT"] = entrypoint
    env["CLAUDE_CODE_SESSION_ATTENDED"] = attended
    return isNonInteractiveLaunch(agent: "claude", env: env) { nil }
  }

  private func isNonInteractiveCodex(_ commandLine: String) -> Bool {
    isNonInteractiveLaunch(agent: "codex", env: [:]) { commandLine.components(separatedBy: " ") }
  }

  func testNonInteractiveLaunchesAreFiltered() {
    XCTAssertTrue(isNonInteractiveClaude(entrypoint: "sdk-cli", attended: "0"), "claude -p")
    for commandLine in [
      "codex exec --json x",
      "codex e x",
      "codex review --uncommitted",
      "codex -a never -c k=v exec x",
      "codex --model=m --search exec x",
      "codex --image=a.png exec x",
      "codex -i a.png b.png -m m exec x",
    ] {
      XCTAssertTrue(isNonInteractiveCodex(commandLine), commandLine)
    }
  }

  func testLaunchesNotProvenNonInteractiveAreNotFiltered() {
    for (launch, entrypoint, attended) in [
      ("対話の claude", "cli", "1"),
      ("非対話の claude の下で起動した対話の claude", "sdk-cli", "1"),
      ("背景のセッションの claude", "cli", "0"),
      ("Agent SDK を使うプログラムが起動した claude", "sdk-ts", "0"),
      ("応答する人の有無を示さない版の claude", "sdk-cli", nil),
      ("起動の種別を示さない版の claude", nil, "0"),
    ] {
      XCTAssertFalse(isNonInteractiveClaude(entrypoint: entrypoint, attended: attended), launch)
    }
    for commandLine in [
      "codex --no-daemon",
      "codex --no-daemon resume review",
      "codex -p review",
      "codex --no-daemon -i a.png review",
      "codex --image a.png - exec",
      "codex -- exec",
      "codex app-server --listen stdio://",
    ] {
      XCTAssertFalse(isNonInteractiveCodex(commandLine), commandLine)
    }
    XCTAssertFalse(
      isNonInteractiveLaunch(agent: "codex", env: [:]) { nil }, "起動引数を読めない codex")
    let inherited = ["CLAUDE_CODE_ENTRYPOINT": "sdk-cli", "CLAUDE_CODE_SESSION_ATTENDED": "0"]
    for agent in ["codex", "agy"] {
      XCTAssertFalse(
        isNonInteractiveLaunch(agent: agent, env: inherited) { [agent] },
        "非対話の claude の下で起動した対話の \(agent)")
    }
  }
}
