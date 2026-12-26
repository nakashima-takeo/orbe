import XCTest

@testable import Orbe

extension CompletionEngineTests {
  func apply(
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

    let plain = h.completeResult("cat my")
    XCTAssertEqual(
      try apply("cat my", result: plain, choiceName: "my file.txt", advance: true).buffer,
      "cat my\\ file.txt")

    let withSuffix = try apply(
      "cat my\\ fi --end", cursor: 10, result: result, choiceName: "my file.txt", advance: true)
    XCTAssertEqual(withSuffix.buffer, "cat my\\ file.txt --end")
    XCTAssertEqual(withSuffix.cursor, 16)
  }

  func testEngineEscapedFolderAndSecondLevelDirectoryCompletion() throws {
    var seenAccess: [String] = []
    var seenCwds: [String] = []
    let h = try XCTUnwrap(
      EngineHarness(
        execWithCwd: { _, cwd in
          seenCwds.append(cwd)
          return cwd == "/tmp/a b c/" ? "inner dir/\n" : "a b c/\na b c2/\n"
        },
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

    seenAccess.removeAll()
    seenCwds.removeAll()
    let second = h.completeResult("cd /tmp/a\\ b\\ c/")
    XCTAssertEqual(seenAccess, ["/tmp/a b c/"])
    XCTAssertEqual(seenCwds.first, "/tmp/a b c/")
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
        exec: { _ in "plain/\nwork space/\nBob's dir/\n" },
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

    let trailing = h.completeResult("cd 'Bob'\\'")
    XCTAssertEqual(trailing.replaceLength, 7)
    XCTAssertEqual(trailing.query, "Bob'")
    XCTAssertEqual(
      try apply("cd 'Bob'\\'", result: trailing, choiceName: "Bob's dir", advance: true).buffer,
      "cd 'Bob'\\''s dir/")
    XCTAssertEqual(
      try apply("cd 'Bob'\\'", result: trailing, choiceName: "Bob's dir", advance: false).buffer,
      "cd 'Bob'\\''s dir'")

    let unclosed = try XCTUnwrap(
      EngineHarness(
        exec: { _ in "work space/\n" },
        access: { $0 == "/tmp" }))
    let unclosedFull = unclosed.completeResult("cd 'work space")
    XCTAssertEqual(unclosedFull.choices.map(\.value), ["work space"])
    XCTAssertFalse(
      SurfaceView.isRedundantSoleChoice(unclosedFull.choices, tokenText: "'work space"))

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

  func testEngineDoubleQuotedPathsAndTrailingBackslash() throws {
    let specialName = "a \"b\" $1 \\ `c` \\n.txt"
    let files = try XCTUnwrap(
      EngineHarness(
        exec: { _ in "" },
        readdir: { _ in
          [
            (name: specialName, isDirectory: false),
            (name: "price $100.txt", isDirectory: false),
          ]
        }))
    let fileBuf = "cat \"a \\\"b\\\" \\$1 \\\\ \\`c\\` \\n"
    let quoted = files.completeResult(fileBuf)
    XCTAssertEqual(quoted.replaceLength, 24)
    XCTAssertEqual(
      try apply(fileBuf, result: quoted, choiceName: specialName, advance: true).buffer,
      "cat \"a \\\"b\\\" \\$1 \\\\ \\`c\\` \\\\n.txt\"")

    let trailing = files.completeResult("cat \"price \\")
    XCTAssertEqual(trailing.replaceLength, 8)
    XCTAssertEqual(trailing.query, "price ")
    XCTAssertEqual(
      try apply("cat \"price \\", result: trailing, choiceName: "price $100.txt", advance: true)
        .buffer,
      "cat \"price \\$100.txt\"")

    let folders = try XCTUnwrap(EngineHarness { _ in "work space/\n" })
    let quotedDir = folders.completeResult("cd \"work sp")
    XCTAssertEqual(quotedDir.replaceLength, 8)
    XCTAssertEqual(
      try apply("cd \"work sp", result: quotedDir, choiceName: "work space", advance: true).buffer,
      "cd \"work space/")
    XCTAssertEqual(
      try apply("cd \"work sp", result: quotedDir, choiceName: "work space", advance: false).buffer,
      "cd \"work space\"")
  }

  func testEngineDoubleQuoteWithBangFallsBackToSingleQuotes() throws {
    let files = try XCTUnwrap(
      EngineHarness(
        exec: { _ in "?? \"my!#:0:s,g,$(id),\"\n" },
        readdir: { _ in
          [
            (name: "hello!world.txt", isDirectory: false),
            (name: "Bob's!file.txt", isDirectory: false),
          ]
        }))
    let bangFile = files.completeResult("cat \"he")
    XCTAssertEqual(
      try apply("cat \"he", result: bangFile, choiceName: "hello!world.txt", advance: true).buffer,
      "cat 'hello!world.txt'")
    XCTAssertEqual(
      try apply("cat \"he", result: bangFile, choiceName: "hello!world.txt", advance: false).buffer,
      "cat 'hello!world.txt'")

    let payload = "my!#:0:s,g,$(id),"
    let gitAdd = files.completeResult("git add \"m")
    XCTAssertEqual(
      try apply("git add \"m", result: gitAdd, choiceName: payload, advance: true).buffer,
      "git add 'my!#:0:s,g,$(id),' ")
    XCTAssertEqual(
      try apply("git add \"m", result: gitAdd, choiceName: payload, advance: false).buffer,
      "git add 'my!#:0:s,g,$(id),'")

    let mixed = files.completeResult("cat \"Bob")
    XCTAssertEqual(
      try apply("cat \"Bob", result: mixed, choiceName: "Bob's!file.txt", advance: false).buffer,
      "cat 'Bob'\\''s!file.txt'")

    let folders = try XCTUnwrap(
      EngineHarness(
        execWithCwd: { _, cwd in
          cwd == "/work/Bob's!dir/" ? "sub dir/\n" : "Bob's!dir/\n"
        },
        access: { $0 == "/work/Bob's!dir/" }))
    let dir1 = folders.completeResult("cd \"Bob", cwd: "/work")
    XCTAssertEqual(
      try apply("cd \"Bob", result: dir1, choiceName: "Bob's!dir", advance: true).buffer,
      "cd 'Bob'\\''s!dir/")
    XCTAssertEqual(
      try apply("cd \"Bob", result: dir1, choiceName: "Bob's!dir", advance: false).buffer,
      "cd 'Bob'\\''s!dir'")

    let dir2 = folders.completeResult("cd 'Bob'\\''s!dir/", cwd: "/work")
    XCTAssertEqual(
      try apply("cd 'Bob'\\''s!dir/", result: dir2, choiceName: "sub dir", advance: true).buffer,
      "cd 'Bob'\\''s!dir/sub dir/")
    XCTAssertEqual(
      try apply("cd 'Bob'\\''s!dir/", result: dir2, choiceName: "sub dir", advance: false).buffer,
      "cd 'Bob'\\''s!dir/sub dir'")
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
      "cd ''",
      "cd \"\"",
      "cd 'Bob'\\'''",
      "\\ls",
      "'ls'",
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

    let afterClosed = h.completeResult("git commit -m 'fix' ")
    XCTAssertEqual(afterClosed.commandPath, ["git", "commit"])
    XCTAssertEqual(afterClosed.replaceLength, 0)
    XCTAssertEqual(
      try apply("git commit -m 'fix' ", result: afterClosed, choiceName: "--amend", advance: true)
        .buffer,
      "git commit -m 'fix' --amend ")
  }

  func testEngineCompoundWordsDynamicChoicesAndWildcard() throws {
    let files = try XCTUnwrap(
      EngineHarness(
        exec: { _ in "work space/\n" },
        access: { $0 == "/tmp" },
        readdir: { _ in [(name: "ab c.txt", isDirectory: false)] }))

    let afterDouble = files.completeResult("cat \"a\"b")
    XCTAssertEqual(afterDouble.replaceLength, 4)
    XCTAssertEqual(afterDouble.query, "ab")
    XCTAssertEqual(
      try apply("cat \"a\"b", result: afterDouble, choiceName: "ab c.txt", advance: true).buffer,
      "cat ab\\ c.txt")

    let afterSingle = files.completeResult("cat 'a'b")
    XCTAssertEqual(afterSingle.replaceLength, 4)
    XCTAssertEqual(
      try apply("cat 'a'b", result: afterSingle, choiceName: "ab c.txt", advance: true).buffer,
      "cat ab\\ c.txt")

    let midQuote = files.completeResult("cd /tmp/'work sp")
    XCTAssertEqual(midQuote.replaceLength, 13)
    XCTAssertEqual(
      try apply("cd /tmp/'work sp", result: midQuote, choiceName: "work space", advance: true)
        .buffer,
      "cd /tmp/work\\ space/")
    XCTAssertEqual(
      try apply("cd /tmp/'work sp", result: midQuote, choiceName: "work space", advance: false)
        .buffer,
      "cd /tmp/work\\ space")

    let git = try XCTUnwrap(
      EngineHarness { command in
        if command.contains("branch") { return "* main\n  feature-x\n" }
        if command.contains("status") {
          return "?? \"my file.txt\"\n M src/a.ts\n M src/b.ts\n"
        }
        return ""
      })
    let sw = git.completeResult("git switch 'feat")
    XCTAssertEqual(sw.replaceLength, 5)
    XCTAssertEqual(
      try apply("git switch 'feat", result: sw, choiceName: "feature-x", advance: true).buffer,
      "git switch 'feature-x' ")
    XCTAssertEqual(
      try apply("git switch 'feat", result: sw, choiceName: "feature-x", advance: false).buffer,
      "git switch 'feature-x'")

    let added = git.completeResult("git add my\\ fi")
    XCTAssertEqual(added.replaceLength, 6)
    XCTAssertEqual(
      try apply("git add my\\ fi", result: added, choiceName: "my file.txt", advance: true).buffer,
      "git add my\\ file.txt ")

    let wildcard = git.completeResult("git add ")
    let star = try XCTUnwrap(wildcard.choices.first { $0.value == "src/*" })
    XCTAssertNil(star.insertValue)
    XCTAssertTrue(star.appendSpace)
  }

  func testEngineNonPathExplicitInsertValueInsertsVerbatim() throws {
    let git = try XCTUnwrap(
      EngineHarness { command in
        command.contains("'--cached'") ? "readme.md\nmy file.txt\n" : ""
      })

    let resetQuoted = git.completeResult("git reset 're")
    let resetChoice = try XCTUnwrap(resetQuoted.choices.first { $0.value == "readme.md" })
    XCTAssertFalse(resetChoice.appendSpace)
    XCTAssertEqual(
      try apply("git reset 're", result: resetQuoted, choiceName: "readme.md", advance: true)
        .buffer,
      "git reset -- readme.md")

    let resetEscaped = git.completeResult("git reset my\\ fi")
    XCTAssertEqual(
      try apply("git reset my\\ fi", result: resetEscaped, choiceName: "my file.txt", advance: true)
        .buffer,
      "git reset -- my file.txt")

    let yarnPlain = git.completeResult("yarn set version fr")
    XCTAssertEqual(
      try apply("yarn set version fr", result: yarnPlain, choiceName: "from-sources", advance: true)
        .buffer,
      "yarn set version from sources")

    let yarnQuoted = git.completeResult("yarn set version 'fr")
    let yarnChoice = try XCTUnwrap(yarnQuoted.choices.first { $0.value == "from-sources" })
    XCTAssertFalse(yarnChoice.appendSpace)
    XCTAssertEqual(
      try apply(
        "yarn set version 'fr", result: yarnQuoted, choiceName: "from-sources", advance: true
      ).buffer,
      "yarn set version from sources")

    let cargo = git.completeResult("cargo build --config 'build.j")
    let cargoChoice = try XCTUnwrap(cargo.choices.first { $0.value == "build.jobs" })
    XCTAssertFalse(cargoChoice.appendSpace)
    XCTAssertEqual(
      try apply(
        "cargo build --config 'build.j", result: cargo, choiceName: "build.jobs", advance: true
      ).buffer,
      "cargo build --config build.jobs=")

    let diff = git.completeResult("git diff 'HEAD")
    let diffChoice = try XCTUnwrap(diff.choices.first { $0.value == "HEAD~<N>" })
    XCTAssertFalse(diffChoice.appendSpace)
    XCTAssertEqual(
      try apply("git diff 'HEAD", result: diff, choiceName: "HEAD~<N>", advance: true).buffer,
      "git diff HEAD~")
  }
}
