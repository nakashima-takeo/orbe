import XCTest

@testable import Orbe

extension CompletionEngineTests {
  func testEngineHomeTildeExpansion() throws {
    var accessed: [String] = []
    let home = try XCTUnwrap(
      EngineHarness(
        execWithCwd: { _, cwd in
          cwd == "/Users/tester/my dir/" ? "sub ~dir/\n" : "work space/\n"
        },
        access: { path in
          accessed.append(path)
          return path == "/Users/tester" || path == "/Users/tester/my dir/"
        },
        home: "/Users/tester"))

    let nestedHome = home.completeResult("cd ~/my\\ dir/", cwd: "/work")
    XCTAssertEqual(accessed, ["/Users/tester/my dir/"])
    XCTAssertEqual(nestedHome.replaceLength, 10)
    XCTAssertEqual(
      try apply("cd ~/my\\ dir/", result: nestedHome, choiceName: "sub ~dir", advance: true).buffer,
      "cd ~/my\\ dir/sub\\ \\~dir/")
    XCTAssertEqual(
      try apply("cd ~/my\\ dir/", result: nestedHome, choiceName: "sub ~dir", advance: false)
        .buffer,
      "cd ~/my\\ dir/sub\\ \\~dir")

    let tildeCompound = home.completeResult("cd ~/'work sp", cwd: "/work")
    XCTAssertEqual(tildeCompound.replaceLength, 10)
    XCTAssertEqual(
      try apply("cd ~/'work sp", result: tildeCompound, choiceName: "work space", advance: true)
        .buffer,
      "cd ~/work\\ space/")
    XCTAssertEqual(
      try apply("cd ~/'work sp", result: tildeCompound, choiceName: "work space", advance: false)
        .buffer,
      "cd ~/work\\ space")

    let homeTilde = home.completeResult("cd ~", cwd: "/work")
    let tildeChoice = try XCTUnwrap(homeTilde.choices.first { $0.value == "~" })
    XCTAssertEqual(tildeChoice.insertValue, "~/")
    XCTAssertEqual(tildeChoice.commitValue, "~")
    XCTAssertFalse(tildeChoice.appendSpace)
  }

  func testEngineLiteralTildeAndHomeFilter() throws {
    let files = try XCTUnwrap(
      EngineHarness(
        execWithCwd: { _, _ in "" },
        readdir: { dir in
          if dir == "/Users/tester" {
            return [
              (name: "~", isDirectory: true),
              (name: "note.txt", isDirectory: false),
            ]
          }
          return [(name: "~", isDirectory: false)]
        },
        home: "/Users/tester"))

    let homeFilter = files.completeResult("rm ~/", cwd: "/work")
    XCTAssertFalse(homeFilter.choices.contains { $0.value == "~" })
    XCTAssertEqual(
      try apply("rm ~/", result: homeFilter, choiceName: "note.txt", advance: true).buffer,
      "rm ~/note.txt")

    let literalFile = files.completeResult("rm \\~", cwd: "/work")
    XCTAssertEqual(literalFile.replaceLength, 2)
    XCTAssertTrue(SurfaceView.isRedundantSoleChoice(literalFile.choices, tokenText: "\\~"))

    let literalDirHarness = try XCTUnwrap(
      EngineHarness(
        exec: { _ in "" },
        readdir: { dir in dir == "/work" ? [(name: "~", isDirectory: true)] : [] }))
    let literalDir = literalDirHarness.completeResult("rm \\~", cwd: "/work")
    XCTAssertEqual(
      try apply("rm \\~", result: literalDir, choiceName: "~", advance: true).buffer, "rm \\~/")
    XCTAssertEqual(
      try apply("rm \\~", result: literalDir, choiceName: "~", advance: false).buffer, "rm \\~")
  }

  func testEngineQuotedTildeAndHiddenTildeSuppression() throws {
    let quoted = try XCTUnwrap(
      EngineHarness(
        execWithCwd: { _, cwd in cwd == "/work/~/" ? "subdir/\n" : "" },
        access: { $0 == "/work/~/" },
        home: "/Users/tester"))

    let singleTilde = quoted.completeResult("cd '~/", cwd: "/work")
    XCTAssertEqual(
      try apply("cd '~/", result: singleTilde, choiceName: "subdir", advance: true).buffer,
      "cd '~/subdir/")
    XCTAssertEqual(
      try apply("cd '~/", result: singleTilde, choiceName: "subdir", advance: false).buffer,
      "cd '~/subdir'")

    let doubleTilde = quoted.completeResult("cd \"~/", cwd: "/work")
    XCTAssertEqual(
      try apply("cd \"~/", result: doubleTilde, choiceName: "subdir", advance: true).buffer,
      "cd \"~/subdir/")
    XCTAssertEqual(
      try apply("cd \"~/", result: doubleTilde, choiceName: "subdir", advance: false).buffer,
      "cd \"~/subdir\"")

    let hiddenCheck = try XCTUnwrap(
      EngineHarness(execWithCwd: { _, _ in "~foo/\n" }, home: "/Users/tester"))
    for (input, tabExpected, enterExpected) in [
      ("cd \\~", "cd \\~foo/", "cd \\~foo"),
      ("cd '~", "cd '~foo/", "cd '~foo'"),
      ("cd \"~", "cd \"~foo/", "cd \"~foo\""),
    ] {
      let result = hiddenCheck.completeResult(input, cwd: "/work")
      XCTAssertEqual(result.choices.map(\.value), ["~foo"], "入力 \(input) で hidden ~ が浮上しないこと")
      XCTAssertEqual(
        try apply(input, result: result, choiceName: "~foo", advance: true).buffer, tabExpected)
      XCTAssertEqual(
        try apply(input, result: result, choiceName: "~foo", advance: false).buffer, enterExpected)
    }

    let realTildeDir = try XCTUnwrap(
      EngineHarness(execWithCwd: { _, _ in "~/\n~foo/\n" }, home: "/Users/tester"))
    let escapedReal = realTildeDir.completeResult("cd \\~", cwd: "/work")
    let realChoice = try XCTUnwrap(escapedReal.choices.first { $0.value == "~" })
    XCTAssertEqual(realChoice.type, "folder")
    XCTAssertEqual(
      try apply("cd \\~", result: escapedReal, choiceName: "~", advance: true).buffer, "cd \\~/")
  }

  func testEngineLeadingEqualsAndNewlineEscaping() throws {
    var accessed: [String] = []
    let h = try XCTUnwrap(
      EngineHarness(
        exec: { _ in "" },
        access: { path in
          accessed.append(path)
          return path == "/work/a\nb/"
        },
        readdir: { dir in
          if dir == "/work/a\nb/" {
            return [(name: "inner.txt", isDirectory: false)]
          }
          return [
            (name: "=foo", isDirectory: false),
            (name: "sec\nret.txt", isDirectory: false),
            (name: "\n=ls", isDirectory: false),
            (name: "a\n\nb", isDirectory: false),
            (name: "a\nb", isDirectory: true),
          ]
        }))

    let leadingEq = h.completeResult("cat =f", cwd: "/work")
    XCTAssertEqual(
      try apply("cat =f", result: leadingEq, choiceName: "=foo", advance: true).buffer,
      "cat \\=foo")

    let lfFile = h.completeResult("rm sec", cwd: "/work")
    XCTAssertEqual(
      try apply("rm sec", result: lfFile, choiceName: "sec\nret.txt", advance: true).buffer,
      "rm sec\"\n\"ret.txt")

    let lfEq = h.completeResult("cat ", cwd: "/work")
    XCTAssertEqual(
      try apply("cat ", result: lfEq, choiceName: "\n=ls", advance: true).buffer,
      "cat \"\n\"=ls")

    let doubleLf = h.completeResult("cat a", cwd: "/work")
    XCTAssertEqual(
      try apply("cat a", result: doubleLf, choiceName: "a\n\nb", advance: true).buffer,
      "cat a\"\n\"\"\n\"b")

    let lfDir1 = h.completeResult("ls a", cwd: "/work")
    XCTAssertEqual(
      try apply("ls a", result: lfDir1, choiceName: "a\nb", advance: true).buffer,
      "ls a\"\n\"b/")
    XCTAssertEqual(
      try apply("ls a", result: lfDir1, choiceName: "a\nb", advance: false).buffer,
      "ls a\"\n\"b")

    accessed.removeAll()
    let lfDir2 = h.completeResult("ls a\"\n\"b/", cwd: "/work")
    XCTAssertEqual(accessed, ["/work/a\nb/"])
    XCTAssertEqual(
      try apply("ls a\"\n\"b/", result: lfDir2, choiceName: "inner.txt", advance: true).buffer,
      "ls a\"\n\"b/inner.txt")
  }

  func testEngineNonAsciiWhitespaceDoesNotSplitTokens() throws {
    var accessed: [String] = []
    let h = try XCTUnwrap(
      EngineHarness(
        execWithCwd: { _, cwd in
          if cwd == "/work/作業\u{3000}フォルダ/" { return "子/\n" }
          if cwd == "/work/Screenshot 10.00\u{202F}AM/" { return "inner/\n" }
          return ""
        },
        access: { path in
          accessed.append(path)
          return path == "/work/作業\u{3000}フォルダ/"
            || path == "/work/Screenshot 10.00\u{202F}AM/"
        },
        readdir: { _ in
          [
            (name: "資料\u{3000}2026.txt", isDirectory: false),
            (name: "Screenshot 10.00.00\u{202F}AM.png", isDirectory: false),
          ]
        }))

    let ideographicFile = h.completeResult("cat 資料\u{3000}20", cwd: "/work")
    XCTAssertEqual(ideographicFile.replaceLength, 5)
    XCTAssertEqual(ideographicFile.query, "資料\u{3000}20")
    XCTAssertEqual(
      try apply(
        "cat 資料\u{3000}20", result: ideographicFile, choiceName: "資料\u{3000}2026.txt",
        advance: true
      ).buffer,
      "cat 資料\u{3000}2026.txt")

    accessed.removeAll()
    let ideographicDir = h.completeResult("cd 作業\u{3000}フォルダ/", cwd: "/work")
    XCTAssertEqual(accessed, ["/work/作業\u{3000}フォルダ/"])
    XCTAssertEqual(ideographicDir.replaceLength, 8)
    XCTAssertEqual(ideographicDir.query, "")
    XCTAssertEqual(
      try apply("cd 作業\u{3000}フォルダ/", result: ideographicDir, choiceName: "子", advance: true)
        .buffer,
      "cd 作業\u{3000}フォルダ/子/")
    XCTAssertEqual(
      try apply("cd 作業\u{3000}フォルダ/", result: ideographicDir, choiceName: "子", advance: false)
        .buffer,
      "cd 作業\u{3000}フォルダ/子")

    let nnbspBuf = "cat Screenshot\\ 10.00.00\u{202F}A"
    let nnbspFile = h.completeResult(nnbspBuf, cwd: "/work")
    XCTAssertEqual(nnbspFile.replaceLength, 22)
    XCTAssertEqual(nnbspFile.query, "Screenshot 10.00.00\u{202F}A")
    XCTAssertEqual(
      try apply(
        nnbspBuf, result: nnbspFile, choiceName: "Screenshot 10.00.00\u{202F}AM.png", advance: true
      ).buffer,
      "cat Screenshot\\ 10.00.00\u{202F}AM.png")

    accessed.removeAll()
    let nnbspDirBuf = "cd Screenshot\\ 10.00\u{202F}AM/"
    let nnbspDir = h.completeResult(nnbspDirBuf, cwd: "/work")
    XCTAssertEqual(accessed, ["/work/Screenshot 10.00\u{202F}AM/"])
    XCTAssertEqual(
      try apply(nnbspDirBuf, result: nnbspDir, choiceName: "inner", advance: true).buffer,
      "cd Screenshot\\ 10.00\u{202F}AM/inner/")
  }

  func testEngineOptionEqualsTildeDoesNotExpandHome() throws {
    var accessed: [String] = []
    let h = try XCTUnwrap(
      EngineHarness(
        execWithCwd: { _, _ in "" },
        access: { path in
          accessed.append(path)
          return path == "/work/~/" || path == "/Users/tester"
        },
        readdir: { dir in
          if dir == "/Users/tester" {
            return [(name: "home.txt", isDirectory: false)]
          }
          if dir == "/work/~/" {
            return [(name: "local.txt", isDirectory: false)]
          }
          return []
        },
        home: "/Users/tester"))

    let positionalHome = h.completeResult("cat ~/", cwd: "/work")
    XCTAssertTrue(positionalHome.choices.contains { $0.value == "home.txt" })
    XCTAssertFalse(positionalHome.choices.contains { $0.value == "local.txt" })

    accessed.removeAll()
    let optUnquoted = h.completeResult("git commit --file=~/", cwd: "/work")
    XCTAssertEqual(accessed, ["/work/~/"])
    XCTAssertEqual(optUnquoted.choices.map(\.value), ["local.txt"])
    XCTAssertEqual(
      try apply("git commit --file=~/", result: optUnquoted, choiceName: "local.txt", advance: true)
        .buffer,
      "git commit --file=\\~/local.txt")

    accessed.removeAll()
    let optQuoted = h.completeResult("git commit --file='~/", cwd: "/work")
    XCTAssertEqual(accessed, ["/work/~/"])
    XCTAssertEqual(optQuoted.choices.map(\.value), ["local.txt"])
    XCTAssertEqual(
      try apply(
        "git commit --file='~/", result: optQuoted, choiceName: "local.txt", advance: false
      ).buffer,
      "git commit --file='~/local.txt'")

    let grepOpt = h.completeResult("grep --file=~/", cwd: "/work")
    XCTAssertEqual(grepOpt.choices.map(\.value), ["local.txt"])
  }
}
