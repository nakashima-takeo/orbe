import XCTest

@testable import orbe_report

final class MessageExtractTests: XCTestCase {

  func testWaitingUsesFirstQuestionOfAgyToolCall() {
    let obj: [String: Any] = [
      "hookEventName": "PreToolUse",
      "conversationId": "c-1",
      "toolCall": [
        "name": "ask_question",
        "id": "t-1",
        "args": [
          "questions": [
            ["question": "どのブランチに入れますか？", "options": ["main"], "is_multi_select": false],
            ["question": "2 問目は使わない"],
          ]
        ],
      ],
    ]
    XCTAssertEqual(agentMessage(state: "waiting", stdin: obj)?.text, "どのブランチに入れますか？")
    XCTAssertEqual(agentMessage(state: "waiting", stdin: obj)?.source, "tool")
  }

  func testWaitingForExitPlanModeHasNoMessage() {
    let obj: [String: Any] = [
      "hook_event_name": "PreToolUse",
      "tool_name": "ExitPlanMode",
      "tool_input": ["plan": "1. まず調べる\n2. 次に直す"],
    ]
    XCTAssertNil(agentMessage(state: "waiting", stdin: obj))
  }

  func testWaitingPrefersMessageOverQuestions() {
    let obj: [String: Any] = [
      "message": "notify",
      "tool_input": ["questions": [["question": "q"]]],
    ]
    XCTAssertEqual(agentMessage(state: "waiting", stdin: obj)?.text, "notify")
    XCTAssertEqual(agentMessage(state: "waiting", stdin: obj)?.source, "notification")
  }

  func testWaitingWithoutUsableFieldsIsNil() {
    XCTAssertNil(agentMessage(state: "waiting", stdin: ["tool_name": "Bash"]))
    XCTAssertNil(agentMessage(state: "waiting", stdin: nil))
    XCTAssertNil(agentMessage(state: "waiting", stdin: ["tool_input": ["questions": "x"]]))
    XCTAssertNil(
      agentMessage(state: "waiting", stdin: ["tool_input": ["questions": [[String: Any]()]]]))
  }

  func testDoneUsesLastAssistantMessage() {
    let obj: [String: Any] = [
      "hook_event_name": "Stop",
      "stop_hook_active": false,
      "last_assistant_message": "PR #142 を作成しました",
      "background_tasks": [[String: Any]](),
    ]
    XCTAssertEqual(agentMessage(state: "done", stdin: obj)?.text, "PR #142 を作成しました")
    XCTAssertEqual(agentMessage(state: "done", stdin: obj)?.source, "tool")
  }

  func testDoneWithoutLastAssistantMessageIsNil() {
    XCTAssertNil(agentMessage(state: "done", stdin: ["session_id": "s1"]))
    XCTAssertNil(agentMessage(state: "done", stdin: nil))
  }

  func testOtherStatesHaveNoMessage() {
    let obj: [String: Any] = ["message": "m", "last_assistant_message": "l"]
    XCTAssertNil(agentMessage(state: "working", stdin: obj))
    XCTAssertNil(agentMessage(state: "idle", stdin: obj))
    XCTAssertNil(agentMessage(state: "clear", stdin: obj))
  }

  func testTruncateDropsC0ControlCharactersExceptNewlineAndTab() {
    XCTAssertEqual(
      truncateMessage("ok\u{1B}[1A\u{1B}[2K\rdone\n\ttab\u{07}\u{00}"), "ok[1A[2Kdone\n\ttab")
    XCTAssertNil(truncateMessage("\u{1B}\u{1B}"), "制御文字だけの文言は空扱い")
  }

  func testTruncateCapsAt1000Characters() {
    let long = String(repeating: "あ", count: 1500)
    XCTAssertEqual(truncateMessage(long)?.count, 1000)
    XCTAssertEqual(truncateMessage(String(repeating: "x", count: 1000))?.count, 1000)
  }

  func testExtractionAppliesTruncation() {
    let obj: [String: Any] = [
      "message": "   ",
      "tool_input": ["questions": [["question": "  q  "]]],
    ]
    XCTAssertEqual(agentMessage(state: "waiting", stdin: obj)?.text, "q")
    XCTAssertEqual(agentMessage(state: "waiting", stdin: obj)?.source, "tool")
  }
}
