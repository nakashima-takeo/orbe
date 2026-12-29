import XCTest

@testable import Orbe

extension CompletionEngineTests {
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
    let h = try XCTUnwrap(EngineHarness { _ in "" })

    let yarnPlain = h.completeResult("yarn set version fr")
    XCTAssertEqual(
      try apply("yarn set version fr", result: yarnPlain, choiceName: "from-sources", advance: true)
        .buffer,
      "yarn set version from sources")

    let yarnQuoted = h.completeResult("yarn set version 'fr")
    let yarnChoice = try XCTUnwrap(yarnQuoted.choices.first { $0.value == "from-sources" })
    XCTAssertFalse(yarnChoice.appendSpace)
    XCTAssertEqual(
      try apply(
        "yarn set version 'fr", result: yarnQuoted, choiceName: "from-sources", advance: true
      ).buffer,
      "yarn set version from sources")

    let cargo = h.completeResult("cargo build --config 'build.j")
    let cargoChoice = try XCTUnwrap(cargo.choices.first { $0.value == "build.jobs" })
    XCTAssertFalse(cargoChoice.appendSpace)
    XCTAssertEqual(
      try apply(
        "cargo build --config 'build.j", result: cargo, choiceName: "build.jobs", advance: true
      ).buffer,
      "cargo build --config build.jobs=")

    let diff = h.completeResult("git diff 'HEAD")
    let diffChoice = try XCTUnwrap(diff.choices.first { $0.value == "HEAD~<N>" })
    XCTAssertFalse(diffChoice.appendSpace)
    XCTAssertEqual(
      try apply("git diff 'HEAD", result: diff, choiceName: "HEAD~<N>", advance: true).buffer,
      "git diff HEAD~")
  }

  func testEngineDynamicExecInsertValueRespectsQuoting() throws {
    let versionsJSON =
      "{\"versions\":[{\"num\":\"1.0$(id)\",\"downloads\":1,"
      + "\"created_at\":\"2026-01-01T00:00:00Z\",\"yanked\":false}]}"
    let h = try XCTUnwrap(
      EngineHarness { command in
        if command.contains("'--cached'") {
          return "readme.md\nmy file.txt\nmy$(echo pwn).txt\nfoo;echo pwn\n"
        }
        if command.contains("crates.io/api/v1/crates/demo/versions") {
          return versionsJSON
        }
        return ""
      })

    let singleInject = h.completeResult("git reset 'my")
    XCTAssertEqual(
      try apply(
        "git reset 'my", result: singleInject, choiceName: "my$(echo pwn).txt", advance: true
      ).buffer,
      "git reset '-- my$(echo pwn).txt' ")
    XCTAssertEqual(
      try apply(
        "git reset 'my", result: singleInject, choiceName: "my$(echo pwn).txt", advance: false
      ).buffer,
      "git reset '-- my$(echo pwn).txt'")

    let doubleInject = h.completeResult("git reset \"my")
    XCTAssertEqual(
      try apply(
        "git reset \"my", result: doubleInject, choiceName: "my$(echo pwn).txt", advance: true
      ).buffer,
      "git reset \"-- my\\$(echo pwn).txt\" ")

    let escapedSemi = h.completeResult("git reset foo\\;")
    XCTAssertEqual(
      try apply("git reset foo\\;", result: escapedSemi, choiceName: "foo;echo pwn", advance: true)
        .buffer,
      "git reset --\\ foo\\;echo\\ pwn ")

    let resetQuoted = h.completeResult("git reset 're")
    XCTAssertEqual(
      try apply("git reset 're", result: resetQuoted, choiceName: "readme.md", advance: true)
        .buffer,
      "git reset '-- readme.md' ")

    let resetEscaped = h.completeResult("git reset my\\ fi")
    XCTAssertEqual(
      try apply("git reset my\\ fi", result: resetEscaped, choiceName: "my file.txt", advance: true)
        .buffer,
      "git reset --\\ my\\ file.txt ")

    let customExec = h.completeResult("cargo install 'demo@")
    XCTAssertEqual(
      try apply(
        "cargo install 'demo@", result: customExec, choiceName: "demo@1.0$(id)", advance: false
      ).buffer,
      "cargo install '1.0$(id)'")
  }
}
