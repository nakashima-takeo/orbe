import Foundation
import OrbeRemoteWire
import XCTest

@testable import Orbe

extension ClaudeRequestTests {
  private static let rule: JSON = [
    "type": "addRules", "behavior": "allow", "destination": "localSettings",
    "rules": [["toolName": "Bash", "ruleContent": "touch one.txt"]],
  ]

  private func alwaysAllows(_ suggestions: Any?) throws -> Content.Choice? {
    let request = Self.open(
      "Bash", subject: "ls",
      try Self.request("Bash", ["command": "ls"], suggestions: suggestions))
    let content = try XCTUnwrap(request.content(localization: Self.localization))
    return content.choices.first { $0.optionId == "allow_always" }
  }

  func testAlwaysAllowExplainsEverythingThatIsSaved() throws {
    XCTAssertEqual(
      try alwaysAllows([Self.rule])?.description,
      """
      次の操作を、確認なしで許可します。
      Bash(touch one.txt)
      有効な範囲: このプロジェクト（自分だけ）
      """)
    let rules: JSON = [
      "type": "addRules", "behavior": "allow", "destination": "projectSettings",
      "rules": [
        ["toolName": "Bash", "ruleContent": "mkfifo zz *"], ["toolName": "WebFetch"],
        ["toolName": "Read", "ruleContent": "//usr/**"],
      ],
    ]
    let folders: JSON = [
      "type": "addDirectories", "directories": ["/usr/作業", "/opt"], "destination": "session",
    ]
    let mode: JSON = ["type": "setMode", "mode": "acceptEdits", "destination": "userSettings"]
    XCTAssertEqual(
      try alwaysAllows([rules, folders, mode])?.description,
      """
      次の操作を、確認なしで許可します。
      Bash(mkfifo zz *)
      WebFetch
      Read(//usr/**)
      有効な範囲: このプロジェクト（共有する設定）

      次のフォルダーを、作業フォルダーに加えます。
      /usr/作業
      /opt
      有効な範囲: この会話の間

      作業フォルダーの中のファイルの編集と、作成・コピー・削除のコマンドを、確認なしで許可します。
      有効な範囲: すべてのプロジェクト
      """)
  }

  func testAlwaysAllowIsNotOfferedForWhatCannotBeExplained() throws {
    let changes: [JSON] = [
      ["type": "later"], ["behavior": "deny"], ["destination": "cliArg"], ["rules": [Any]()],
      ["rules": [["ruleContent": "ls"]]],
      ["rules": [["toolName": "Bash", "ruleContent": "a\u{202e}b"]]],
      ["type": "addDirectories", "directories": [1]],
      ["type": "setMode", "mode": "bypassPermissions"],
    ]
    for change in changes {
      let unknown = Self.rule.merging(change) { $1 }
      XCTAssertNil(try alwaysAllows([Self.rule, unknown]), "\(change)")
    }
    for suggestions in [nil, [Any](), "all"] as [Any?] {
      XCTAssertNil(try alwaysAllows(suggestions), "\(String(describing: suggestions))")
    }
  }

  private func decision(
    _ request: OpenRequest, _ optionId: String, text: String? = nil
  ) throws -> JSON {
    guard case .raised(_, let hook?) = request.source else { throw CocoaError(.coderInvalidValue) }
    let answer = RemoteRequestAnswer(requestId: request.id, optionId: optionId, text: text)
    return try Self.decision(hook.output(for: request.decision(for: answer)))
  }

  private static func decision(_ output: String?) throws -> JSON {
    let object = try object(output)
    XCTAssertEqual(Array(object.keys), ["hookSpecificOutput"])
    let output = try XCTUnwrap(object["hookSpecificOutput"] as? JSON)
    XCTAssertEqual(output["hookEventName"] as? String, "PermissionRequest")
    return try XCTUnwrap(output["decision"] as? JSON)
  }

  func testAPermissionIsReturnedInTheFormClaudeReads() throws {
    let request = Self.open(
      "Bash", subject: "ls",
      try Self.request("Bash", ["command": "ls"], suggestions: [Self.rule]))
    let expected: [String: JSON] = [
      "allow_once": ["behavior": "allow"],
      "allow_always": ["behavior": "allow", "updatedPermissions": [Self.rule]],
      "reject": ["behavior": "deny", "message": "The user declined this tool use."],
      "interrupt": ["behavior": "deny", "message": "The user interrupted.", "interrupt": true],
    ]
    XCTAssertEqual(Set(request.choices.map(\.id)), Set(expected.keys))
    for (optionId, decision) in expected {
      XCTAssertEqual(
        try self.decision(request, optionId) as NSDictionary, decision as NSDictionary, optionId)
    }
  }

  func testAPlanIsApprovedInTheChosenModeOrRevisedWithAMessage() throws {
    let input: JSON = ["plan": "1. 直す", "planFilePath": "/plan.md"]
    let request = Self.open(
      "ExitPlanMode", subject: "1. 直す", try Self.request("ExitPlanMode", input))
    for (optionId, mode) in [("approve_accept_edits", "acceptEdits"), ("approve", "default")] {
      let permissions = [["type": "setMode", "mode": mode, "destination": "session"]]
      XCTAssertEqual(
        try decision(request, optionId) as NSDictionary,
        ["behavior": "allow", "updatedInput": input, "updatedPermissions": permissions],
        optionId)
    }
    XCTAssertEqual(
      try decision(request, "revise", text: " 段階を分けて\nください ") as NSDictionary,
      ["behavior": "deny", "message": " 段階を分けて\nください "])
  }

  func testTheAnswersAreAddedToTheInputOfTheQuestion() throws {
    let long = String(repeating: "赤", count: 1_001)
    let questions: [JSON] = [
      ["question": "色は？", "multiSelect": true, "options": [["label": long], ["label": "青"]]],
      ["question": "理由は？"],
    ]
    let input: JSON = ["questions": questions, "added": 1]
    let hook = try Self.request("AskUserQuestion", input)
    let request = Self.open("AskUserQuestion", subject: "色は？", hook)
    XCTAssertEqual(
      request.content(localization: Self.localization)?.questions?.first?.options.first?.label,
      String(long.prefix(999)) + "…")
    let answer = RemoteRequestAnswer(
      requestId: request.id,
      answers: [
        .init(questionId: "1", optionIds: [], text: "好きな色"),
        .init(questionId: "0", optionIds: ["1", "0"], text: nil),
      ])
    var answered = input
    answered["answers"] = ["色は？": "\(long), 青", "理由は？": "好きな色"]
    XCTAssertEqual(
      try Self.decision(hook.output(for: request.decision(for: answer))) as NSDictionary,
      ["behavior": "allow", "updatedInput": answered])
  }

  func testATextIsTakenOnlyWhereItIsRequired() throws {
    let permission = Self.open(
      "Bash", subject: "ls", try Self.request("Bash", ["command": "ls"]))
    let plan = Self.open("ExitPlanMode", try Self.request("ExitPlanMode", ["plan": "1. 直す"]))
    let longest = String(repeating: "a", count: ControlParams.maxPromptBytes)
    XCTAssertNoThrow(try decision(plan, "revise", text: longest))
    func assertRefused(_ request: OpenRequest, _ answers: [(String, String?)]) {
      for (optionId, text) in answers {
        XCTAssertThrowsError(try decision(request, optionId, text: text), optionId) {
          XCTAssertEqual(($0 as? ControlError)?.code, -32602, optionId)
        }
      }
    }
    assertRefused(permission, [("allow_once", "a"), ("reject", ""), ("revise", "a")])
    assertRefused(
      plan,
      [
        ("approve", "a"), ("interrupt", "a"), ("revise", nil), ("revise", " \n"),
        ("revise", longest + "a"),
      ])
    let question = Self.open(
      "AskUserQuestion",
      try Self.request("AskUserQuestion", ["questions": [["question": "理由は？"]]]))
    let explained = { (text: String) in
      try question.decision(
        for: RemoteRequestAnswer(
          requestId: question.id, answers: [.init(questionId: "0", optionIds: [], text: text)]))
    }
    XCTAssertNoThrow(try explained(longest))
    XCTAssertThrowsError(try explained(longest + "a")) {
      XCTAssertEqual(($0 as? ControlError)?.code, -32602)
    }
  }
}
