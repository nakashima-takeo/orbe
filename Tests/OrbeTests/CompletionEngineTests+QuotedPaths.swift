import JavaScriptCore
import XCTest

@testable import Orbe

extension CompletionEngineTests {
  private func apply(
    _ buffer: String, cursor: Int? = nil, result: CompletionResult, choiceName: String,
    advance: Bool
  ) throws -> (buffer: String, cursor: Int) {
    let choice = try XCTUnwrap(
      result.choices.first { $0.value == choiceName },
      "候補 \(choiceName) が見つからない: \(result.choices.map(\.value))")
    let cur = cursor ?? buffer.unicodeScalars.count
    let start = max(0, cur - result.replaceLength)
    return SurfaceView.applyChoice(
      buffer: buffer, replaceStart: start, replaceEnd: cur,
      insert: choice.text(advance: advance), appendSpace: advance && choice.appendSpace)
  }

  func testEngineEscapedSpaceFileCompletionAndSuffixPreservation() throws {
    let h = try XCTUnwrap(
      EngineHarness(
        exec: { _ in "" },
        readdir: { _ in [(name: "my file.txt", isDirectory: false)] }))
    let buffer = "cat my\\ fi"
    let result = h.completeResult(buffer)
    XCTAssertEqual(result.replaceLength, 6)
    XCTAssertEqual(result.query, "my fi")

    let tab = try apply(buffer, result: result, choiceName: "my file.txt", advance: true)
    XCTAssertEqual(tab.buffer, "cat my\\ file.txt")
    XCTAssertEqual(tab.cursor, 16)

    let enter = try apply(buffer, result: result, choiceName: "my file.txt", advance: false)
    XCTAssertEqual(enter.buffer, "cat my\\ file.txt")
    XCTAssertEqual(enter.cursor, 16)

    let withSuffix = try apply(
      "cat my\\ fi --end", cursor: 10, result: result, choiceName: "my file.txt", advance: true)
    XCTAssertEqual(withSuffix.buffer, "cat my\\ file.txt --end")
    XCTAssertEqual(withSuffix.cursor, 16)
  }

  func testEngineEscapedFolderAndSecondLevelDirectoryCompletion() throws {
    var seenAccess: [String] = []
    let h = try XCTUnwrap(
      EngineHarness(
        exec: { _ in "a b c/\na b c2/\n" },
        access: { path in
          seenAccess.append(path)
          return path == "/tmp" || path == "/tmp/a b c/"
        }))

    let first = h.completeResult("cd /tmp/a\\ b\\ c")
    XCTAssertEqual(first.replaceLength, 12)
    XCTAssertEqual(first.query, "a b c")
    XCTAssertEqual(
      try apply("cd /tmp/a\\ b\\ c", result: first, choiceName: "a b c", advance: true).buffer,
      "cd /tmp/a\\ b\\ c/")
    XCTAssertEqual(
      try apply("cd /tmp/a\\ b\\ c", result: first, choiceName: "a b c", advance: false).buffer,
      "cd /tmp/a\\ b\\ c")

    let secondHarness = try XCTUnwrap(
      EngineHarness(
        exec: { _ in "inner dir/\n" },
        access: { path in
          seenAccess.append(path)
          return path == "/tmp/a b c/"
        }))
    let second = secondHarness.completeResult("cd /tmp/a\\ b\\ c/")
    XCTAssertTrue(seenAccess.contains("/tmp/a b c/"))
    XCTAssertEqual(second.replaceLength, 13)
    XCTAssertEqual(second.query, "")
    XCTAssertEqual(
      try apply("cd /tmp/a\\ b\\ c/", result: second, choiceName: "inner dir", advance: true)
        .buffer,
      "cd /tmp/a\\ b\\ c/inner\\ dir/")
    XCTAssertEqual(
      try apply("cd /tmp/a\\ b\\ c/", result: second, choiceName: "inner dir", advance: false)
        .buffer,
      "cd /tmp/a\\ b\\ c/inner\\ dir")
  }

  func testEngineSingleQuotedPathsAndApostropheChains() throws {
    let h = try XCTUnwrap(
      EngineHarness(
        exec: { _ in "plain/\nwork space/\n" },
        access: { $0 == "/tmp" }))

    let abs = h.completeResult("cd '/tmp/pl")
    XCTAssertEqual(abs.replaceLength, 8)
    XCTAssertEqual(
      try apply("cd '/tmp/pl", result: abs, choiceName: "plain", advance: true).buffer,
      "cd '/tmp/plain/")
    XCTAssertEqual(
      try apply("cd '/tmp/pl", result: abs, choiceName: "plain", advance: false).buffer,
      "cd '/tmp/plain'")

    let rel = h.completeResult("cd 'work sp")
    XCTAssertEqual(rel.replaceLength, 8)
    XCTAssertEqual(
      try apply("cd 'work sp", result: rel, choiceName: "work space", advance: true).buffer,
      "cd 'work space/")
    XCTAssertEqual(
      try apply("cd 'work sp", result: rel, choiceName: "work space", advance: false).buffer,
      "cd 'work space'")

    let nested = try XCTUnwrap(
      EngineHarness(
        exec: { _ in "child dir/\n" },
        access: { $0 == "/tmp/Bob's dir/" }))
    let chain = nested.completeResult("cd 'Bob'\\''s dir/", cwd: "/tmp")
    XCTAssertEqual(chain.replaceLength, 14)
    XCTAssertEqual(
      try apply("cd 'Bob'\\''s dir/", result: chain, choiceName: "child dir", advance: true).buffer,
      "cd 'Bob'\\''s dir/child dir/")
    XCTAssertEqual(
      try apply("cd 'Bob'\\''s dir/", result: chain, choiceName: "child dir", advance: false)
        .buffer,
      "cd 'Bob'\\''s dir/child dir'")
  }

  func testEngineSuppressesClosedQuotesAndEscapedCommandName() throws {
    let h = try XCTUnwrap(
      EngineHarness(
        exec: { _ in "plain/\nplain2/\n" },
        access: { _ in true },
        readdir: { _ in [(name: "my file.txt", isDirectory: false)] }))

    for input in [
      "cd '/tmp/plain'",
      "cd '/tmp/plain/'",
      "cd \"/tmp/plain\"",
      "cd \"/tmp/plain/\"",
      "\\ls",
    ] {
      let result = h.completeResult(input)
      XCTAssertTrue(result.choices.isEmpty, "抑止対象 \(input) で候補が出ないこと")
      XCTAssertEqual(result.replaceLength, 0)
    }

    let confirmed = h.completeResult("\\ls my\\ fi")
    XCTAssertEqual(confirmed.commandPath, ["ls"])
    XCTAssertEqual(
      try apply("\\ls my\\ fi", result: confirmed, choiceName: "my file.txt", advance: false)
        .buffer,
      "\\ls my\\ file.txt")
  }

  func testEngineDoubleQuotesDynamicChoicesAndPlainSpecs() throws {
    let files = try XCTUnwrap(
      EngineHarness(
        exec: { _ in "" },
        readdir: { _ in [(name: "price $100.txt", isDirectory: false)] }))
    let quoted = files.completeResult("cat \"price ")
    XCTAssertEqual(quoted.replaceLength, 7)
    XCTAssertEqual(
      try apply("cat \"price ", result: quoted, choiceName: "price $100.txt", advance: true).buffer,
      "cat \"price \\$100.txt\"")

    let branches = try XCTUnwrap(EngineHarness { _ in "* main\n  feature-x\n" })
    let sw = branches.completeResult("git switch 'feat")
    XCTAssertEqual(sw.replaceLength, 5)
    XCTAssertEqual(
      try apply("git switch 'feat", result: sw, choiceName: "feature-x", advance: true).buffer,
      "git switch 'feature-x' ")
    XCTAssertEqual(
      try apply("git switch 'feat", result: sw, choiceName: "feature-x", advance: false).buffer,
      "git switch 'feature-x'")

    let staged = try XCTUnwrap(EngineHarness { _ in "?? \"my file.txt\"\n" })
    let added = staged.completeResult("git add my\\ fi")
    XCTAssertEqual(added.replaceLength, 6)
    XCTAssertEqual(
      try apply("git add my\\ fi", result: added, choiceName: "my file.txt", advance: true).buffer,
      "git add my\\ file.txt ")
    XCTAssertEqual(
      try apply("git add my\\ fi", result: added, choiceName: "my file.txt", advance: false).buffer,
      "git add my\\ file.txt")

    let yarn = branches.completeResult("yarn set version fr")
    XCTAssertEqual(
      try apply("yarn set version fr", result: yarn, choiceName: "from-sources", advance: true)
        .buffer,
      "yarn set version from sources")
  }

  func testEngineTildeCompoundLiteralTildeMultilineAndEmoji() throws {
    let home = try XCTUnwrap(
      EngineHarness(
        exec: { _ in "work space/\n" },
        access: { $0 == "/tmp" }))
    let tilde = home.completeResult("cd ~/'work sp")
    XCTAssertEqual(tilde.replaceLength, 10)
    XCTAssertEqual(
      try apply("cd ~/'work sp", result: tilde, choiceName: "work space", advance: true).buffer,
      "cd ~/work\\ space/")
    XCTAssertEqual(
      try apply("cd ~/'work sp", result: tilde, choiceName: "work space", advance: false).buffer,
      "cd ~/work\\ space")

    let literal = try XCTUnwrap(
      EngineHarness(
        exec: { _ in "" },
        readdir: { _ in
          [
            (name: "~", isDirectory: false),
            (name: "myfile.txt", isDirectory: false),
            (name: "🚀 app.txt", isDirectory: false),
          ]
        }))
    let rmTilde = literal.completeResult("rm \\~")
    XCTAssertEqual(rmTilde.replaceLength, 2)
    XCTAssertTrue(SurfaceView.isRedundantSoleChoice(rmTilde.choices, tokenText: "\\~"))

    let cont = literal.completeResult("cat my\\\nfi")
    XCTAssertEqual(cont.replaceLength, 6)
    XCTAssertEqual(
      try apply("cat my\\\nfi", result: cont, choiceName: "myfile.txt", advance: true).buffer,
      "cat myfile.txt")

    let emoji = literal.completeResult("cat '🚀 a")
    XCTAssertEqual(emoji.replaceLength, 4)
    let emojiTab = try apply("cat '🚀 a", result: emoji, choiceName: "🚀 app.txt", advance: true)
    XCTAssertEqual(emojiTab.buffer, "cat '🚀 app.txt'")
    XCTAssertEqual(emojiTab.cursor, emojiTab.buffer.unicodeScalars.count)
  }
}
