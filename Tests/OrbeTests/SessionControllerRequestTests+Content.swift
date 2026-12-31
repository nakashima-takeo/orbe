import Foundation
import OrbeRemoteWire
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension SessionControllerRequestTests {
  private typealias Content = RemoteRequestContent

  func testTheMaterialsOfAPermissionAreRead() throws {
    let command = "swift test \\\n  --filter A"
    _ = try converse(
      Self.permission([
        "title": command, "kind": "execute", "rawInput": ["command": command],
        "content": [
          ["type": "content", "content": ["type": "text", "text": "テストを実行する"]],
          ["type": "diff", "path": "/a.swift", "oldText": "a\nb\n", "newText": "a\nc\n"],
          [
            "type": "diff", "path": "/large.txt", "oldText": "",
            "newText": String(repeating: "\n", count: 20_001),
          ],
        ],
      ]))
    let row = try XCTUnwrap(rows().first)
    XCTAssertEqual(row.heading, #"swift test \"#)
    let content = try content(row.requestId)
    let materials = try XCTUnwrap(content.materials)
    let expected: [Content.Material] = [
      Content.Material(kind: "command", text: command, truncated: false),
      Content.Material(kind: "text", text: "テストを実行する", truncated: false),
      Content.Material(
        diffOf: "/a.swift", added: 1, removed: 1,
        rows: [
          Content.Row(kind: "context", text: "a"), Content.Row(kind: "removed", text: "b"),
          Content.Row(kind: "added", text: "c"),
        ], truncated: false),
      Content.Material(diffOf: "/large.txt", added: nil, removed: nil, rows: nil, truncated: true),
    ]
    XCTAssertEqual(Array(materials.dropLast()), expected)
    XCTAssertEqual(materials.last?.kind, "arguments")
    XCTAssertEqual(materials.last?.text?.contains(#""command""#), true)
    XCTAssertEqual(content.omittedMaterials, 0)
  }

  func testTheTextsOfAnOptionAreCutAt1000Characters() throws {
    let long = String(repeating: "あ", count: 1_001)
    let question: [String: Any] = [
      "question": "どれにしますか", "header": "案", "multiSelect": false,
      "options": [
        ["label": long, "description": "1 行目\n" + long],
        ["label": "案\nA", "description": "1 行目\n2 行目\n"],
      ],
    ]
    _ = try converse(Self.ask([question]))
    let row = try XCTUnwrap(rows().first)
    XCTAssertEqual(
      try content(row.requestId).questions?.first?.options,
      [
        Content.Option(
          optionId: "0", label: String(long.prefix(999)) + "…",
          description: "1 行目\n" + String(long.prefix(994)) + "…"),
        Content.Option(optionId: "1", label: "案 A", description: "1 行目\n2 行目"),
      ])
  }

  func testTheHeadingIsAPathOrATitleCutToOneLine() throws {
    let long = String(repeating: "あ", count: 300)
    let cases: [([String: Any], String)] = [
      (
        [
          "title": "Edit", "kind": "edit",
          "content": [["type": "diff", "path": "/a.swift", "oldText": "a", "newText": "b"]],
        ], "/a.swift"
      ),
      (["title": "Fetch example.com", "kind": "fetch"], "Fetch example.com"),
      (["title": long, "kind": "execute"], String(long.prefix(199)) + "…"),
    ]
    for (toolCall, heading) in cases {
      let (_, hub) = try converse(Self.permission(toolCall))
      XCTAssertEqual(try rows().map(\.heading), [heading])
      XCTAssertEqual(try choose("cli:allow", for: hub.inquiries[0].id), .accepted)
    }
  }

  func testAWaitingTerminalIsListedButNotAnswered() throws {
    let tab = try XCTUnwrap(session.controlResolveTab(1))
    let date = Date(timeIntervalSince1970: 1_798_694_050.123)
    let id = "tab-1-1798694050123"
    try receiver.assertFollows("端末の待ち") {
      setReportedState(
        tab, "waiting", at: date, message: AgentMessage(text: "Approve\ncommand?"),
        command: "codex", sessionId: "c-1")
    }
    let row = RemoteRequest(
      requestId: id, tabId: 1, job: nil, agent: "codex", kind: nil, heading: "Approve command?",
      raisedAt: RemoteTimestamp(date), answerable: false, reason: "mac_only")
    XCTAssertEqual(receiver.requests, [row])
    let refused = try phone.call("get_request", ["requestId": id])["error"] as? [String: Any]
    XCTAssertEqual(refused?["code"] as? Int, -32000)
    XCTAssertEqual(refused?["message"] as? String, "request has no content")
    XCTAssertEqual(try choose("interrupt", for: id), .notDelivered(.macOnly))

    try receiver.assertFollows("文言") {
      setReportedState(
        tab, "waiting", message: AgentMessage(text: "Run?"), command: "codex", sessionId: "c-1")
    }
    XCTAssertEqual(receiver.requests.map(\.requestId), [id], "待ちが続く間は、同じ行のまま")
    XCTAssertEqual(receiver.requests.map(\.heading), ["Run?"])

    try receiver.assertFollows("待ちの終わり") {
      setReportedState(tab, "working", command: "codex", sessionId: "c-1")
    }
    XCTAssertEqual(receiver.requests, [])
    XCTAssertEqual(try choose("interrupt", for: id), .notDelivered(.notFound))
  }

  func testTheQuestionsOfAgyAreReadButNotAnswered() throws {
    let tab = try XCTUnwrap(session.controlResolveTab(1))
    let questions = [
      AgentHookReport.Question(
        question: "色は\u{202E}？", options: ["赤\u{200B}", "青"], multiSelect: false),
      AgentHookReport.Question(question: "果物は？", options: ["りんご"], multiSelect: true),
    ]
    let report = AgentHookReport(
      agent: "agy", state: "waiting", sessionId: "a-1",
      message: AgentMessage(text: "確認", source: "tool"), questions: questions)
    try receiver.assertFollows("質問") { tab.terminalBody?.applyReport(report, now: Date()) }
    let row = try XCTUnwrap(receiver.requests.first)
    XCTAssertEqual([row.agent, row.kind, row.heading], ["agy", "question", "色は？"])
    XCTAssertFalse(row.answerable)
    let expected = [
      Content.Question(
        questionId: "0", header: nil, question: "色は？", multiSelect: false, freeText: false,
        options: Content.options("赤", "青")),
      Content.Question(
        questionId: "1", header: nil, question: "果物は？", multiSelect: true, freeText: false,
        options: Content.options("りんご")),
    ]
    XCTAssertEqual(
      try content(row.requestId),
      Content(requestId: row.requestId, questions: expected, choices: []))
    XCTAssertEqual(
      try answer(
        RemoteRequestAnswer(
          requestId: row.requestId, answers: [.init(questionId: "0", optionIds: ["0"])])),
      .notDelivered(.macOnly))
  }
}

extension RemoteRequestContent {
  static func options(_ labels: String...) -> [Option] {
    labels.enumerated().map { Option(optionId: String($0), label: $1, description: nil) }
  }
}
