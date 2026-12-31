import Foundation
import OrbeRemoteWire
import OrbeTerminalWire
import XCTest

@testable import Orbe

final class ClaudeRequestTests: OrbeTestCase {
  typealias Content = RemoteRequestContent
  typealias JSON = [String: Any]

  static let localization = LocalizationStore(language: .ja)
  private static let cwd = "/usr/作業\u{202E}"
  private static let shownCwd = #"/usr/作業\u{202E}"#

  static func request(
    _ toolName: String, _ toolInput: JSON, suggestions: Any? = nil, currentText: String? = nil
  ) throws -> ClaudeRequest {
    var input: JSON = ["tool_name": toolName, "tool_input": toolInput, "cwd": cwd]
    input["permission_suggestions"] = suggestions
    return try XCTUnwrap(
      ClaudeRequest(input: .fromFoundation(input), currentText: currentText), toolName)
  }

  static func open(
    _ toolName: String, subject: String? = nil, _ hook: ClaudeRequest?, endsWithNotice: Bool = true
  ) -> OpenRequest {
    let raised = RaisedRequest(
      .raised(toolName: toolName, subject: subject), of: "claude", endsWithNotice: endsWithNotice,
      receivedAt: Date())
    return OpenRequest(raised, hook: hook, tabId: 1)
  }

  static func object(_ json: String?) throws -> JSON {
    let data = Data(try XCTUnwrap(json).utf8)
    return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? JSON)
  }

  private func content(_ request: OpenRequest) throws -> Content {
    try XCTUnwrap(request.content(localization: Self.localization))
  }

  private struct Case {
    let toolName: String
    let toolInput: JSON
    var subject: String?
    let heading: String
    let title: String
    var materials: [Content.Material] = []
  }

  private static func command(_ text: String) -> Content.Material {
    Content.Material(kind: "command", text: text, truncated: false)
  }

  private static func text(_ text: String) -> Content.Material {
    Content.Material(kind: "text", text: text, truncated: false)
  }

  private static func diff(_ path: String, _ old: String, _ new: String) -> Content.Material {
    Content.Material(
      diffOf: path, added: 1, removed: 1,
      rows: [
        Content.Row(kind: "context", text: "a"), Content.Row(kind: "removed", text: old),
        Content.Row(kind: "added", text: new),
      ], truncated: false)
  }

  private static let script = "swift test \\\n  --filter A"
  private static let edit: JSON = [
    "file_path": "/a.swift", "old_string": "a\nb\n", "new_string": "a\nc\n",
  ]
  private static let cases = [
    Case(
      toolName: "Bash", toolInput: ["command": script, "description": "テストを実行する"],
      subject: script, heading: #"swift test \"#, title: #"swift test \"#,
      materials: [command(script), text("テストを実行する")]),
    Case(
      toolName: "Bash",
      toolInput: ["command": "ls", "description": "一覧", "dangerouslyDisableSandbox": true],
      subject: "ls", heading: "ls", title: "ls",
      materials: [command("ls"), text("dangerouslyDisableSandbox: true"), text("一覧")]),
    Case(
      toolName: "Monitor", toolInput: ["command": "tail -f a.log", "description": "記録を見る"],
      subject: "tail -f a.log", heading: "tail -f a.log", title: "Monitor tail -f a.log",
      materials: [command("tail -f a.log"), text("記録を見る")]),
    Case(
      toolName: "Read", toolInput: ["file_path": "/a.swift"], subject: "/a.swift",
      heading: "/a.swift", title: "Read /a.swift"),
    Case(
      toolName: "Edit", toolInput: edit.merging(["replace_all": false]) { $1 },
      subject: "/a.swift", heading: "/a.swift", title: "Edit /a.swift",
      materials: [diff("/a.swift", "b", "c")]),
    Case(
      toolName: "Edit", toolInput: edit.merging(["replace_all": true]) { $1 },
      subject: "/a.swift", heading: "/a.swift", title: "Edit /a.swift",
      materials: [text("replace_all: true"), diff("/a.swift", "b", "c")]),
    Case(
      toolName: "Write", toolInput: ["file_path": "/a.txt", "content": "a\nnew\n"],
      subject: "/a.txt", heading: "/a.txt", title: "Write /a.txt",
      materials: [diff("/a.txt", "old", "new")]),
    Case(
      toolName: "NotebookEdit",
      toolInput: ["notebook_path": "/a.ipynb", "new_source": "x = 1", "edit_mode": "replace"],
      subject: "/a.ipynb", heading: "/a.ipynb", title: "NotebookEdit /a.ipynb",
      materials: [text("x = 1")]),
    Case(
      toolName: "NotebookEdit",
      toolInput: ["notebook_path": "/a.ipynb", "new_source": "", "edit_mode": "delete"],
      subject: "/a.ipynb", heading: "/a.ipynb", title: "NotebookEdit /a.ipynb",
      materials: [text("edit_mode: delete")]),
    Case(
      toolName: "WebFetch", toolInput: ["url": "https://example.com", "prompt": "要約"],
      subject: "https://example.com", heading: "https://example.com",
      title: "WebFetch https://example.com"),
    Case(
      toolName: "mcp__docs__search", toolInput: ["query": "x"], heading: "mcp__docs__search",
      title: "mcp__docs__search"),
  ]

  func testThePermissionOfEachToolShowsWhatItDoes() throws {
    for item in Self.cases {
      let hook = try Self.request(item.toolName, item.toolInput, currentText: "a\nold\n")
      let request = Self.open(item.toolName, subject: item.subject, hook)
      XCTAssertEqual(request.row.kind, "permission", item.toolName)
      XCTAssertEqual(request.row.heading, item.heading, item.toolName)
      XCTAssertTrue(request.row.answerable, item.toolName)
      XCTAssertNil(request.row.background, item.toolName)
      let content = try content(request)
      XCTAssertEqual([content.kind, content.title], ["permission", item.title], item.toolName)
      XCTAssertEqual(content.cwd, Self.shownCwd, item.toolName)
      let materials = try XCTUnwrap(content.materials)
      XCTAssertEqual(Array(materials.dropLast()), item.materials, item.toolName)
      XCTAssertEqual(materials.last?.kind, "arguments", item.toolName)
      for key in item.toolInput.keys {
        XCTAssertEqual(
          materials.last?.text?.contains("\"\(key)\""), true, "\(item.toolName) \(key)")
      }
      XCTAssertEqual(
        content.choices.map(\.optionId), ["allow_once", "reject", "interrupt"], item.toolName)
    }
    let unread = try Self.request("Write", ["file_path": "/a.txt", "content": "new"])
    XCTAssertEqual(unread.materials.items, [], "今の中身を読めなければ、パスだけ")
  }

  func testANewFileIsShownWithoutARemovedLine() throws {
    let hook = try Self.request(
      "Write", ["file_path": "/a.txt", "content": "a\nb"], currentText: "")
    XCTAssertEqual(
      try content(Self.open("Write", subject: "/a.txt", hook)).materials?.first,
      Content.Material(
        diffOf: "/a.txt", added: 2, removed: 0,
        rows: [Content.Row(kind: "added", text: "a"), Content.Row(kind: "added", text: "b")],
        truncated: false))
  }

  func testHiddenCharactersInAPermissionTitleAreShownNotRemoved() throws {
    let path = "/a\u{202E}txt.sh\u{7F}"
    let hook = try Self.request("Edit", ["file_path": path, "old_string": "a", "new_string": "b"])
    let request = Self.open("Edit", subject: path, hook)
    XCTAssertEqual(request.row.heading, #"/a\u{202E}txt.sh\u{007F}"#)
    XCTAssertEqual(try content(request).title, #"Edit /a\u{202E}txt.sh\u{007F}"#)
    XCTAssertEqual(AgentRequestReport.Request.raised(subject: path).validated?.subject, path)
  }

  func testAPlanIsShownLikeAPermission() throws {
    let plan = "# ログイン画面の作り直し\n\n1. 見た目を直す"
    let hook = try Self.request("ExitPlanMode", ["plan": plan, "planFilePath": "/plan.md"])
    let request = Self.open("ExitPlanMode", subject: "# ログイン画面の作り直し", hook)
    XCTAssertEqual(request.row.kind, "plan")
    XCTAssertEqual(request.row.heading, "ログイン画面の作り直し")
    let content = try content(request)
    XCTAssertEqual(
      [content.kind, content.title, content.cwd],
      ["plan", "ログイン画面の作り直し", Self.shownCwd])
    XCTAssertEqual(
      content.materials?.first, Content.Material(kind: "text", text: plan, truncated: false))
    XCTAssertEqual(
      content.choices,
      [
        .init(
          optionId: "approve_accept_edits", label: "承認（編集は自動で許可）", kind: "allow_always",
          description: """
            作業フォルダーの中のファイルの編集と、作成・移動・コピー・削除のコマンドを、確認なしで許可します。
            有効な範囲: この会話の間
            """),
        .init(optionId: "approve", label: "承認（編集ごとに確認）", kind: "allow_once"),
        .init(optionId: "revise", label: "修正を依頼", kind: "reject", requiresText: true),
        .init(optionId: "interrupt", label: "中断", kind: "interrupt"),
      ])
  }

  func testAQuestionIsReadEvenWithoutTheOptionalParts() throws {
    let questions: [JSON] = [
      [
        "question": "色は？", "header": "色", "multiSelect": true,
        "options": [["label": "赤", "description": "暖色"], ["label": "青"]],
      ],
      ["question": "理由は？"],
    ]
    let hook = try Self.request("AskUserQuestion", ["questions": questions])
    let request = Self.open("AskUserQuestion", subject: "色は？", hook)
    XCTAssertEqual([request.row.kind, request.row.heading], ["question", "色は？"])
    let content = try content(request)
    XCTAssertEqual(content.cwd, Self.shownCwd)
    XCTAssertEqual(
      content.questions,
      [
        Content.Question(
          questionId: "0", header: "色", question: "色は？", multiSelect: true, freeText: true,
          options: [
            Content.Option(optionId: "0", label: "赤", description: "暖色"),
            Content.Option(optionId: "1", label: "青", description: nil),
          ]),
        Content.Question(
          questionId: "1", header: nil, question: "理由は？", multiSelect: false, freeText: true,
          options: []),
      ])
    XCTAssertEqual(content.choices.map(\.optionId), ["interrupt"])
  }

  func testAnInputThatCannotBeAnsweredIsNotRead() {
    let inputs: [JSON] = [
      [:], ["tool_name": "Bash"], ["tool_name": "Bash", "tool_input": 1],
      ["tool_name": "AskUserQuestion", "tool_input": JSON()],
      ["tool_name": "AskUserQuestion", "tool_input": ["questions": [Any]()]],
      ["tool_name": "AskUserQuestion", "tool_input": ["questions": [["header": "色"]]]],
      ["tool_name": "ExitPlanMode", "tool_input": JSON()],
    ]
    for input in inputs {
      XCTAssertNil(ClaudeRequest(input: .fromFoundation(input), currentText: nil), "\(input)")
    }
  }

  func testARequestWithoutItsHookIsListedButCannotBeAnswered() throws {
    let request = Self.open("Bash", subject: "ls", nil)
    XCTAssertEqual(request.row.heading, "ls")
    XCTAssertFalse(request.row.answerable)
    XCTAssertEqual(request.row.reason, "mac_only")
    XCTAssertNil(request.content(localization: Self.localization))
  }

  func testARequestOfABackgroundConversationIsMarkedAndCannotBeInterrupted() throws {
    let raised = RaisedRequest(
      .raised(subject: "ls", background: Self.cwd), of: "claude", endsWithNotice: false,
      receivedAt: Date())
    let request = OpenRequest(
      raised, hook: try Self.request("Bash", ["command": "ls"]), tabId: 1)
    XCTAssertEqual(request.row.tabId, 1)
    XCTAssertEqual(request.row.background, RemoteRequest.Background(cwd: Self.shownCwd))
    XCTAssertEqual(try content(request).choices.map(\.optionId), ["allow_once", "reject"])
  }
}
