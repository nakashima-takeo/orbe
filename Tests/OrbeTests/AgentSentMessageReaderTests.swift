import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

final class AgentSentMessageReaderTests: OrbeTestCase {
  private var roots: AgentRecordRoots!
  private var reader: AgentSentMessageReader!

  override func setUpWithError() throws {
    try super.setUpWithError()
    roots = try makeAgentRecordRoots(
      in: TestScratch.caseDir.appendingPathComponent("records", isDirectory: true))
    reader = AgentSentMessageReader(
      roots: roots, claudeLocator: ClaudeSessionLocator(projectsDir: roots.claudeProjectsDir))
  }

  private func write(_ lines: [String], to url: URL) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(lines.joined(separator: "\n").utf8).write(to: url)
  }

  private func texts(_ command: String, _ id: String) -> [String]? {
    reader.lookup(command: command, sessionId: id).value?.all.map(\.text)
  }

  private func claudeRow(_ text: String, _ id: String) -> String {
    #"{"display":"\#(text)","pastedContents":{},"timestamp":1790000000000,"sessionId":"\#(id)"}"#
  }

  func testClaudeHistoryCountsSentTextButNotCommandsTheCLIHandles() throws {
    let row = claudeRow
    try write(
      [
        row("/model opus", "a"), row("最初の文\\n    2 行目", "a"), "{壊れた行", row("/review 12", "a"),
        row("/bg 続けて", "a"), row("/clear", "commands"), row("/plugins", "commands"),
        row("/extra-usage", "commands"),
      ], to: roots.claudeHistoryURL)

    XCTAssertEqual(texts("claude", "a"), ["最初の文 2 行目", "/review 12", "/bg 続けて"])
    XCTAssertEqual(
      reader.lookup(command: "claude", sessionId: "a").value?.first.sentAt,
      Date(timeIntervalSince1970: 1_790_000_000))
    XCTAssertEqual(reader.lookup(command: "claude", sessionId: "commands"), .absent)
    XCTAssertEqual(reader.lookup(command: "claude", sessionId: "no-transcript"), .absent)
  }

  func testClaudeAttachmentMarksDoNotHideWhatWasTyped() throws {
    try write(
      [
        "[Pasted text #1 +11 lines] 直して", "[Image #1]\\n[Image #2] 並べて", "左を [Image #3] と同じに",
        "[Pasted text #2 +3 lines]", "[下書き] を消して",
      ].map { claudeRow($0, "a") }, to: roots.claudeHistoryURL)

    XCTAssertEqual(
      texts("claude", "a"),
      ["直して", "並べて", "左を [Image #3] と同じに", "[Pasted text #2 +3 lines]", "[下書き] を消して"])
  }

  func testClaudeWithNothingSentInHistoryIsAbsentOnlyWhenTheTranscriptHasNoSentText() throws {
    XCTAssertEqual(
      reader.lookup(command: "claude", sessionId: "typed"), .unavailable, "履歴のファイルが無い")
    func transcript(_ id: String, _ rows: [String]) throws {
      try write(rows, to: roots.claudeProjectsDir.appendingPathComponent("-repo/\(id).jsonl"))
    }
    let sent = #"{"type":"user","entrypoint":"cli","message":{"role":"user","content":"頼みごと"}}"#
    try transcript("typed", [#"{"type":"summary"}"#, sent])
    try transcript(
      "blocks",
      [
        #"{"type":"user","entrypoint":"cli","origin":{"kind":"human"},"#
          + #""message":{"role":"user","content":[{"type":"text","text":"頼みごと"}]}}"#
      ])
    try transcript("sdk", [sent.replacingOccurrences(of: #""cli""#, with: #""sdk-cli""#)])
    try transcript(
      "hidden",
      [
        #"{"type":"user","isMeta":true,"message":{"role":"user","content":"補足"}}"#,
        #"{"type":"user","origin":{"kind":"peer"},"message":{"role":"user","content":"通知"}}"#,
        #"{"type":"user","message":{"role":"user","content":"<command-name>/model</command-name>"}}"#,
      ])

    let onlyCommands = ["typed", "sdk", "hidden"].map { claudeRow("/voice", $0) }
    for history in [[], onlyCommands] {
      try write(history, to: roots.claudeHistoryURL)
      for id in ["typed", "blocks"] {
        XCTAssertEqual(
          reader.lookup(command: "claude", sessionId: id), .unavailable, "\(id) \(history)")
      }
      XCTAssertEqual(reader.lookup(command: "claude", sessionId: "sdk"), .absent, "\(history)")
      XCTAssertEqual(reader.lookup(command: "claude", sessionId: "hidden"), .absent, "\(history)")
    }
  }

  func testClaudeTranscriptIsAbsentOnlyWhenWhatWasReadSettlesIt() throws {
    try write([], to: roots.claudeHistoryURL)
    let filler =
      #"{"type":"assistant","message":{"role":"assistant","content":"\#(String(repeating: "x", count: 300_000))"}}"#
    func lookup(_ id: String, _ rows: [String]) throws -> AgentRecordLookup<SentMessages> {
      try write(rows, to: roots.claudeProjectsDir.appendingPathComponent("-repo/\(id).jsonl"))
      return reader.lookup(command: "claude", sessionId: id)
    }

    XCTAssertEqual(try lookup("long", [#"{"type":"summary"}"#, filler]), .unavailable)
    XCTAssertEqual(
      try lookup("long-sdk", [#"{"type":"attachment","entrypoint":"sdk-cli"}"#, filler]), .absent)
    XCTAssertEqual(
      try lookup("unreadable", [#"{"type":"user","message":{"role":"user","parts":["頼みごと"]}}"#]),
      .unavailable)
  }

  func testHistoryRowsThatCannotBeReadAreUnavailableForTheirConversation() throws {
    try write(
      [
        #"{"display":"頼みごと","timestamp":"2026-12-31T00:00:00Z","sessionId":"a"}"#,
        claudeRow("/clear", "b"), #"{"display":"頼みごと","timestamp":1790000000000,"id":"b"}"#,
        claudeRow("/clear", "c"),
      ], to: roots.claudeHistoryURL)
    try write(
      [
        #"{"session_id":"a","ts":1790000000,"message":"頼みごと"}"#,
        #"{"thread_id":"b","ts":1790000000,"text":"頼みごと"}"#,
      ], to: roots.codexHistoryURL)

    for command in ["claude", "codex"] {
      XCTAssertEqual(reader.lookup(command: command, sessionId: "a"), .unavailable, command)
      XCTAssertEqual(reader.lookup(command: command, sessionId: "b"), .unavailable, command)
      XCTAssertEqual(reader.lookup(command: command, sessionId: "c"), .absent, command)
    }
  }

  func testCodexWithoutHistoryRowIsAbsentUnlessHistoryIsConfigured() throws {
    XCTAssertEqual(reader.lookup(command: "codex", sessionId: "a"), .unavailable, "履歴のファイルが無い")
    try write(
      [#"{"session_id":"a","ts":1790000000,"text":"頼みごと"}"#], to: roots.codexHistoryURL)
    XCTAssertEqual(texts("codex", "a"), ["頼みごと"])
    XCTAssertEqual(reader.lookup(command: "codex", sessionId: "b"), .absent)

    try write([#"model = "x""#, "[history]", #"persistence = "none""#], to: roots.codexConfigURL)
    XCTAssertEqual(reader.lookup(command: "codex", sessionId: "b"), .unavailable)
  }

  func testAgyReadsOnlyTheRequestInsideEachUserInput() throws {
    func input(_ content: String, at time: String) -> String {
      #"{"type":"USER_INPUT","created_at":"\#(time)","content":"\#(content)"}"#
    }
    let overOneMiB = String(repeating: "x", count: 1_500_000)
    let filler = #"{"type":"PLANNER_RESPONSE","content":"\#(overOneMiB)"}"#
    try write(
      [
        input(#"<USER_REQUEST>\n最初\n</USER_REQUEST>\n<META>x</META>"#, at: "2026-12-27T01:02:03Z"),
        input("<USER_REQUEST>区切りをまたぐ文</USER_REQUEST>\(overOneMiB)", at: "2026-12-27T02:03:04Z"),
        input("<USER_REQUEST>閉じタグの無い文", at: "2026-12-28T01:02:03Z"),
        input("タグの無い文", at: "2026-12-29T01:02:03Z"), #"{"type":"USER_INPUT","created_"#,
      ], to: agyTranscriptURL("a", in: roots))
    try write([filler], to: agyTranscriptURL("child", in: roots))

    XCTAssertEqual(texts("agy", "a"), ["最初", "区切りをまたぐ文", "閉じタグの無い文", "タグの無い文"])
    XCTAssertEqual(reader.lookup(command: "agy", sessionId: "child"), .absent)
    XCTAssertEqual(reader.lookup(command: "agy", sessionId: "missing"), .unavailable)
    XCTAssertEqual(reader.lookup(command: "other", sessionId: "a"), .unavailable)
  }

  func testAgyIsAbsentOnlyWhenEveryUserInputWasRead() throws {
    func lookup(_ row: String) throws -> AgentRecordLookup<SentMessages> {
      try write([row], to: agyTranscriptURL("a", in: roots))
      return reader.lookup(command: "agy", sessionId: "a")
    }

    for row in [
      #"{"type":"USER_INPUT","created_at":1790000000,"content":"頼みごと"}"#,
      #"{"type":"USER_INPUT","created_at":"12/31/2026","content":"頼みごと"}"#,
      #"{"type":"USER_INPUT","created_at":"2026-12-31T00:00:00Z","parts":["頼みごと"]}"#,
      #"{"kind":"USER_INPUT","created_at":"2026-12-31T00:00:00Z","content":"頼みごと"}"#,
      "{壊れた行",
    ] {
      XCTAssertEqual(try lookup(row), .unavailable, row)
    }
    for row in [
      #"{"type":"TOOL_RESULT","content":{"type":"USER_INPUT"}}"#,
      #"{"type":"USER_INPUT","created_at":"2026-12-31T00:00:00Z","content":"<USER_REQUEST> </USER_REQUEST>"}"#,
      #"{"type":"SYSTEM_MESSAGE"}"# + "\n{書き込み途中の行", "",
    ] {
      XCTAssertEqual(try lookup(row), .absent, row)
    }
  }
}
