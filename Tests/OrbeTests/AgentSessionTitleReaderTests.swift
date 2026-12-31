import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

final class AgentSessionTitleReaderTests: OrbeTestCase {
  func makeRoots(_ name: String = "roots") throws -> AgentRecordRoots {
    let base = TestScratch.caseDir.appendingPathComponent(name, isDirectory: true)
    return try makeAgentRecordRoots(in: base)
  }

  func writeUTF8(_ text: String, to url: URL) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url, options: .atomic)
  }

  func claudeJSONLURL(
    roots: AgentRecordRoots, dirName: String, sessionId: String
  ) -> URL {
    roots.claudeProjectsDir
      .appendingPathComponent(dirName, isDirectory: true)
      .appendingPathComponent("\(sessionId).jsonl")
  }

  func paddingBlock(bytes: Int) -> String {
    let line = "{\"type\":\"user\",\"text\":\"" + String(repeating: "x", count: 960) + "\"}\n"
    let lineBytes = line.utf8.count
    let count = max(0, bytes / lineBytes)
    var text = String(repeating: line, count: count)
    let remainder = bytes - text.utf8.count
    if remainder >= 3 {
      text += "{" + String(repeating: " ", count: remainder - 3) + "}\n"
    }
    return text
  }

  func testUnsupportedCommandAndUnsafeSessionIdReturnAbsentEvenIfFileExists() throws {
    let roots = try makeRoots()
    let reader = AgentSessionTitleReader(roots: roots)
    try writeUTF8(
      "title: \"escaped\"\n", to: roots.agyAnnotationsDir.appendingPathComponent("..pbtxt"))
    let parentEscape = roots.agyAnnotationsDir.deletingLastPathComponent()
      .appendingPathComponent("escape.pbtxt")
    try writeUTF8("title: \"secret\"\n", to: parentEscape)
    try writeUTF8(
      "{\"id\":\"..\",\"thread_name\":\"bad\"}\n{\"id\":\"valid\",\"thread_name\":\"ok\"}\n",
      to: roots.codexSessionIndexURL)

    XCTAssertEqual(reader.lookup(command: "unknown", sessionId: "valid"), .absent)
    for badId in ["", ".", "..", "../escape", "a/b", "a b", "id:1"] {
      XCTAssertEqual(reader.lookup(command: "agy", sessionId: badId), .absent, "agy: \(badId)")
      XCTAssertEqual(reader.lookup(command: "codex", sessionId: badId), .absent, "codex: \(badId)")
      XCTAssertEqual(
        reader.lookup(command: "claude", sessionId: badId, cwdHints: ["/tmp"]), .absent,
        "claude: \(badId)")
    }
    XCTAssertEqual(reader.lookup(command: "codex", sessionId: "valid"), .found("ok"))
  }

  func testCodexUsesLastEntryHandlesClearsMalformedLinesAndBounds() throws {
    let roots = try makeRoots()
    let reader = AgentSessionTitleReader(roots: roots)
    XCTAssertEqual(reader.lookup(command: "codex", sessionId: "c-1"), .absent, "ファイル不在は .absent")

    let content = [
      #"{"id":"c-1","thread_name":"initial excerpt"}"#,
      #"not valid json"#,
      #"{"id":"c-2","thread_name":"Keep"}"#,
      #"{"id":"c-1","thread_name":"AI\tSummary\u202E"}"#,
      #"{"id":"c-3","thread_name":"temp"}"#,
      #"{"id":"c-3","thread_name":"\u202E   "}"#,
      #"{"id":"c-1","thread_name":"partial-write"#,
    ].joined(separator: "\r\n")
    try writeUTF8(content, to: roots.codexSessionIndexURL)

    XCTAssertEqual(reader.lookup(command: "codex", sessionId: "c-1"), .found("AI Summary"))
    XCTAssertEqual(reader.lookup(command: "codex", sessionId: "c-2"), .found("Keep"))
    XCTAssertEqual(reader.lookup(command: "codex", sessionId: "c-3"), .absent, "無害化後空なら解除")

    let fd = open(roots.codexSessionIndexURL.path, O_CREAT | O_WRONLY | O_TRUNC, 0o644)
    XCTAssertGreaterThanOrEqual(fd, 0)
    XCTAssertEqual(ftruncate(fd, off_t(AgentSessionTitleReader.maxCodexIndexBytes + 1)), 0)
    close(fd)
    XCTAssertEqual(reader.lookup(command: "codex", sessionId: "c-1"), .unavailable)

    try FileManager.default.removeItem(at: roots.codexSessionIndexURL)
    try FileManager.default.createDirectory(
      at: roots.codexSessionIndexURL, withIntermediateDirectories: true)
    XCTAssertEqual(
      reader.lookup(command: "codex", sessionId: "c-1"), .unavailable, "ディレクトリは .unavailable")
  }

  func testTitlesWrittenInAnUnknownFormAreUnavailable() throws {
    let roots = try makeRoots()
    let reader = AgentSessionTitleReader(roots: roots)
    try writeUTF8(
      #"{"type":"ai-title","title":"会話名","sessionId":"a"}"#,
      to: claudeJSONLURL(roots: roots, dirName: "-proj", sessionId: "a"))
    try writeUTF8(#"{"id":"a","name":"会話名"}"#, to: roots.codexSessionIndexURL)
    try writeUTF8(
      "title: { text: \"会話名\" }", to: roots.agyAnnotationsDir.appendingPathComponent("a.pbtxt"))

    for command in ["claude", "codex", "agy"] {
      XCTAssertEqual(
        reader.lookup(command: command, sessionId: "a", cwdHints: ["/proj"]), .unavailable, command)
    }
    XCTAssertEqual(reader.lookup(command: "codex", sessionId: "b"), .absent)
  }

  func testDeeplyNestedRowsAreReadOnABackgroundQueue() throws {
    let roots = try makeRoots()
    let reader = AgentSessionTitleReader(roots: roots)
    let nested = [470, 510].map {
      String(repeating: #"{"a":"#, count: $0) + "1" + String(repeating: "}", count: $0)
    }
    try writeUTF8(
      nested.map { #"{"type":"user","mode":"ai-title","content":\#($0)}"# + "\n" }.joined()
        + #"{"type":"ai-title","aiTitle":"Claude"}"#,
      to: claudeJSONLURL(roots: roots, dirName: "-proj", sessionId: "s-1"))
    try writeUTF8(
      nested.enumerated().map {
        #"{"id":"c-\#($0)","thread_name":"Codex","content":\#($1)}"#
      }.joined(separator: "\n"), to: roots.codexSessionIndexURL)

    var results: [AgentRecordLookup<String>] = []
    // main スレッドはスタックが大きく、読み取りに使うキューでは足りなくなる深さでも落ちない。
    DispatchQueue(label: "dev.orbe.tests.session-title").async {
      let read = [("claude", "s-1"), ("codex", "c-0"), ("codex", "c-1")].map {
        reader.lookup(command: $0, sessionId: $1, cwdHints: ["/proj"])
      }
      DispatchQueue.main.async { results = read }
    }
    pumpMain(until: { !results.isEmpty }, "読み終える")

    XCTAssertEqual(results, [.found("Claude"), .found("Codex"), .found("Codex")])
  }

  func testAgyParsesTopLevelTitleEscapesAndIgnoresNestedTitles() throws {
    let roots = try makeRoots()
    let reader = AgentSessionTitleReader(roots: roots)
    let url = roots.agyAnnotationsDir.appendingPathComponent("a-1.pbtxt")

    let pbtxt = """
      # 先頭コメント
      plan_execute: true
      title: "old"
      nested { title: "ignored-brace" # }
        sub < title: "ignored-angle" >
      }
      items: [{ title: "ignored-list" }]
      [pkg.ext]: "meta"
      raw_bytes: "\\377\\376" # title 以外のトップレベル非 UTF-8 バイト列と隣接連結は許容
                 '\\x80'
      title: '\\344\\274\\232\\350\\251\\261' # 隣接連結の途中コメント
             " \\x41\\uD83D\\uDE00\\U00000021\\t\\"ok\\""
      """
    try writeUTF8(pbtxt, to: url)
    XCTAssertEqual(reader.lookup(command: "agy", sessionId: "a-1"), .found("会話 A😀! \"ok\""))

    try writeUTF8("plan_execute: true\n", to: url)
    XCTAssertEqual(reader.lookup(command: "agy", sessionId: "a-1"), .absent, "title 欠落は .absent")

    try writeUTF8("title: \"  \\n\\t \"\n", to: url)
    XCTAssertEqual(reader.lookup(command: "agy", sessionId: "a-1"), .absent, "無害化後空は .absent")
  }

  func testAgyReturnsUnavailableForMalformedOrOversizedAndDoesNotCacheUnavailable() throws {
    let roots = try makeRoots()
    let reader = AgentSessionTitleReader(roots: roots)
    let url = roots.agyAnnotationsDir.appendingPathComponent("a-err.pbtxt")

    let malformedInputs = [
      #"title: "unterminated"#,
      #"nested { title: "x""#,
      #"title: "\q""#,
      #"title: "\400""#,
      #"title: "\uD83D""#,
      #"title: "\xff\xfe""#,
      #"raw_bytes: "\xff"#,
      #"raw_bytes: "\q""#,
      #"raw_bytes: "ok" "broken"#,
      "title:",
    ]
    for sample in malformedInputs {
      try writeUTF8(sample, to: url)
      XCTAssertEqual(
        reader.lookup(command: "agy", sessionId: "a-err"), .unavailable, "構文異常: \(sample)")
    }

    let broken = #"title: "broken"#
    let fixed = #"title: "fixed""#
    XCTAssertEqual(broken.utf8.count, fixed.utf8.count)
    try writeUTF8(broken, to: url)
    var st = stat()
    XCTAssertEqual(stat(url.path, &st), 0)
    XCTAssertEqual(reader.lookup(command: "agy", sessionId: "a-err"), .unavailable)

    let fd = open(url.path, O_WRONLY | O_TRUNC)
    XCTAssertGreaterThanOrEqual(fd, 0)
    _ = fixed.withCString { Darwin.write(fd, $0, fixed.utf8.count) }
    var times = [st.st_atimespec, st.st_mtimespec]
    XCTAssertEqual(futimens(fd, &times), 0)
    close(fd)
    XCTAssertEqual(
      reader.lookup(command: "agy", sessionId: "a-err"), .found("fixed"),
      ".unavailable はキャッシュされず同一 Stamp の修復後すぐ .found を返す")

    let oversized =
      "title: \"" + String(repeating: "a", count: AgentSessionTitleReader.maxAgyAnnotationBytes)
      + "\""
    try writeUTF8(oversized, to: url)
    XCTAssertEqual(reader.lookup(command: "agy", sessionId: "a-err"), .unavailable)
  }

  func testWholeClaudeRecordIsSearchedOnlyWhenRequested() throws {
    let roots = try makeRoots()
    let padding = paddingBlock(bytes: 1_200_000)
    let title = #"{"type":"ai-title","aiTitle":"先頭の題","sessionId":"titled"}"# + "\n"
    try writeUTF8(
      title + padding, to: claudeJSONLURL(roots: roots, dirName: "-proj", sessionId: "titled"))
    try writeUTF8(
      padding, to: claudeJSONLURL(roots: roots, dirName: "-proj", sessionId: "untitled"))

    let tail = AgentSessionTitleReader(roots: roots)
    let whole = AgentSessionTitleReader(roots: roots, searchesWholeClaudeRecord: true)
    for id in ["titled", "untitled"] {
      XCTAssertEqual(
        tail.lookup(command: "claude", sessionId: id, cwdHints: ["/proj"]), .unavailable, id)
    }
    XCTAssertEqual(
      whole.lookup(command: "claude", sessionId: "titled", cwdHints: ["/proj"]), .found("先頭の題"))
    XCTAssertEqual(
      whole.lookup(command: "claude", sessionId: "untitled", cwdHints: ["/proj"]), .absent)
  }

  func testPermissionDeniedReturnsUnavailableAcrossAllCLIsAndRecovers() throws {
    let roots = try makeRoots()
    let reader = AgentSessionTitleReader(roots: roots)
    let claudeURL = claudeJSONLURL(roots: roots, dirName: "-proj", sessionId: "s-perm")
    let agyURL = roots.agyAnnotationsDir.appendingPathComponent("a-perm.pbtxt")
    try writeUTF8("{\"type\":\"ai-title\",\"aiTitle\":\"C\"}\n", to: claudeURL)
    try writeUTF8("{\"id\":\"x-perm\",\"thread_name\":\"X\"}\n", to: roots.codexSessionIndexURL)
    try writeUTF8("title: \"A\"\n", to: agyURL)

    let targets = [claudeURL.path, roots.codexSessionIndexURL.path, agyURL.path]
    for path in targets { XCTAssertEqual(chmod(path, 0), 0) }
    defer { for path in targets { _ = chmod(path, 0o644) } }

    let probe = open(agyURL.path, O_RDONLY)
    if probe >= 0 {
      close(probe)
      throw XCTSkip("特権ユーザー環境では chmod 000 でも読取可能")
    }

    XCTAssertEqual(
      reader.lookup(command: "claude", sessionId: "s-perm", cwdHints: ["/proj"]), .unavailable)
    XCTAssertEqual(reader.lookup(command: "codex", sessionId: "x-perm"), .unavailable)
    XCTAssertEqual(reader.lookup(command: "agy", sessionId: "a-perm"), .unavailable)

    for path in targets { XCTAssertEqual(chmod(path, 0o644), 0) }
    XCTAssertEqual(
      reader.lookup(command: "claude", sessionId: "s-perm", cwdHints: ["/proj"]), .found("C"))
    XCTAssertEqual(reader.lookup(command: "codex", sessionId: "x-perm"), .found("X"))
    XCTAssertEqual(reader.lookup(command: "agy", sessionId: "a-perm"), .found("A"))
  }
}
