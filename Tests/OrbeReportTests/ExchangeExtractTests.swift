import OrbeTerminalWire
import XCTest

@testable import orbe_report

final class ExchangeExtractTests: XCTestCase {
  func testThePromptIsTakenFromTheReportThatStartsWork() {
    let claude = ["hook_event_name": "UserPromptSubmit", "prompt": " 1. 直す\n\t`a` \u{1b}[0m\n"]
    XCTAssertEqual(promptPassage(state: "working", stdin: claude)?.text, "1. 直す\n\t`a` [0m")
    XCTAssertEqual(
      promptPassage(state: "working", stdin: ["lastUserInput": "調べて"])?.text, "調べて")

    for state in ["idle", "waiting", "done", "clear"] {
      XCTAssertNil(promptPassage(state: state, stdin: ["lastUserInput": "調べて"]), state)
    }
    for unusable in [["prompt": " \n"], ["prompt": 1], [:]] as [[String: Any]] {
      XCTAssertNil(promptPassage(state: "working", stdin: unusable), "\(unusable)")
    }
  }

  func testAFinishedBackgroundTaskIsNotAPrompt() {
    let notice: [String: Any] = [
      "prompt": "<task-notification>\n<task-id>b1</task-id>\n</task-notification>",
      "prompt_id": "p-2",
    ]
    XCTAssertNil(promptPassage(state: "working", stdin: notice))
    XCTAssertEqual(turnId(from: notice), "p-2")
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
