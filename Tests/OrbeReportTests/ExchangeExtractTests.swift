import OrbeTerminalWire
import XCTest

@testable import orbe_report

final class ExchangeExtractTests: XCTestCase {
  func testThePromptIsTakenFromTheReportThatStartsWork() {
    let claude = ["hook_event_name": "UserPromptSubmit", "prompt": " 1. 直す\n\t`a` \u{1b}[0m\n"]
    XCTAssertEqual(
      promptPassage(agent: "claude", state: "working", stdin: claude)?.text,
      "1. 直す\n\t`a` [0m")
    XCTAssertEqual(
      promptPassage(agent: "agy", state: "working", stdin: ["lastUserInput": "調べて"])?.text, "調べて")

    for state in ["idle", "waiting", "done", "clear"] {
      XCTAssertNil(
        promptPassage(agent: "agy", state: state, stdin: ["lastUserInput": "調べて"]), state)
    }
    for unusable in [["prompt": " \n"], ["prompt": 1], [:]] as [[String: Any]] {
      XCTAssertNil(
        promptPassage(agent: "claude", state: "working", stdin: unusable), "\(unusable)")
    }
  }

  func testTheLinesClaudePutsAroundPastedTextAreNotPartOfThePrompt() {
    func prompt(_ text: String, of agent: String = "claude") -> String? {
      promptPassage(agent: agent, state: "working", stdin: ["prompt": text])?.text
    }
    let pasted = """
      これを直す
      <pasted_content id="e4a5">
      - `a` $1 \\1

      \t<pasted_content id="e4a5">
      </pasted_content id="e4a5">
      続き
      <pasted_content id="0b1c">
      b
      </pasted_content id="0b1c">
      """
    XCTAssertEqual(
      prompt(pasted),
      """
      これを直す
      - `a` $1 \\1

      \t<pasted_content id="e4a5">
      続き
      b
      """)
    XCTAssertEqual(prompt(pasted, of: "codex"), pasted)

    for kept in [
      "<pasted_content id=\"a\">\nx\n</pasted_content id=\"b\">",
      "<pasted_content id=\"a\">\nx",
      "x\n</pasted_content id=\"a\">",
      "x <pasted_content id=\"a\">\nx\n</pasted_content id=\"a\">",
      "<pasted_content id=\"a\">\nx\n</pasted_content id=\"a\"> x",
    ] {
      XCTAssertEqual(prompt(kept), kept)
    }
  }

  func testALongPasteIsCutWithoutLeavingItsOpeningLine() {
    let long = String(repeating: "あ", count: Passage.byteLimit)
    let passage = promptPassage(
      agent: "claude", state: "working",
      stdin: ["prompt": "<pasted_content id=\"a\">\n\(long)\n</pasted_content id=\"a\">"])
    XCTAssertEqual(passage, Passage(long))
    XCTAssertEqual(passage?.truncated, true)
  }

  func testWhatClaudeSendsByItselfIsNotAPrompt() {
    for text in [
      "<task-notification>\n<task-id>b1</task-id>\n</task-notification>",
      "<agent-message from=\"kid\">\n報告\n</agent-message>",
      "Your claude.ai usage limit has reset. Continue the task you were working on",
      "Your claude.ai usage is available again before the usage-limit reset. Continue the task",
    ] {
      let notice = ["prompt": text, "prompt_id": "p-2"]
      XCTAssertNil(promptPassage(agent: "claude", state: "working", stdin: notice), text)
      XCTAssertEqual(turnId(from: notice), "p-2")
    }

    let fromAnotherSession =
      "<cross-session-message from=\"s-2\">\n直して\n</cross-session-message>"
    XCTAssertEqual(
      promptPassage(agent: "claude", state: "working", stdin: ["prompt": fromAnotherSession])?.text,
      fromAnotherSession)
  }

  func testTheResponseIsTakenWhetherOrNotBackgroundWorkIsLeft() {
    for tasks in [[], [["status": "running"]]] {
      let stop: [String: Any] = [
        "hook_event_name": "Stop", "last_assistant_message": "# 結果\n\n| a |\n",
        "background_tasks": tasks,
      ]
      XCTAssertEqual(responsePassage(state: "done", stdin: stop)?.text, "# 結果\n\n| a |")
      XCTAssertNil(responsePassage(state: "working", stdin: stop))
    }
    XCTAssertNil(responsePassage(state: "done", stdin: ["fullyIdle": true]))
  }

  func testTheTextOfAnAPIErrorIsNotAResponse() {
    let failure = ["hook_event_name": "StopFailure", "last_assistant_message": "API Error"]
    XCTAssertNil(responsePassage(state: "done", stdin: failure))
  }

  func testOnlyATurnThatEndedInAFailureIsReportedAsFailed() {
    let limited = [
      "hook_event_name": "Notification", "notification_type": "quota_auto_resume_disabled",
    ]
    for failure in [["hook_event_name": "StopFailure"], limited] {
      XCTAssertTrue(hasFailedTurn(state: "done", stdin: failure), "\(failure)")
      XCTAssertFalse(hasFailedTurn(state: "working", stdin: failure), "\(failure)")
    }
    XCTAssertFalse(hasFailedTurn(state: "done", stdin: ["hook_event_name": "Stop"]))
  }

  func testTheTurnIsNamedByEachCLI() {
    XCTAssertEqual(turnId(from: ["prompt_id": "p-1"]), "p-1")
    XCTAssertEqual(turnId(from: ["turn_id": "t-1"]), "t-1")
    for unusable in [["turn_id": ""], ["turn_id": 1], ["prompt_id": "--flag"], [:]]
      as [[String: Any]]
    {
      XCTAssertNil(turnId(from: unusable), "\(unusable)")
    }
    XCTAssertNil(turnId(from: nil))
  }

  func testEveryQuestionOfAgyIsCarriedWithItsOptions() {
    let asked: [String: Any] = [
      "toolCall": [
        "args": [
          "questions": [
            ["question": "色は？", "options": ["赤", "青\u{1b}"], "is_multi_select": true],
            ["question": "名前は？"],
          ]
        ]
      ]
    ]
    XCTAssertEqual(
      agentQuestions(state: "waiting", stdin: asked),
      [
        .init(question: "色は？", options: ["赤", "青"], multiSelect: true),
        .init(question: "名前は？", options: [], multiSelect: false),
      ])
    XCTAssertNil(agentQuestions(state: "working", stdin: asked))
    XCTAssertNil(
      agentQuestions(
        state: "waiting", stdin: ["tool_input": ["questions": [["question": "claude の質問"]]]]))
  }
}
