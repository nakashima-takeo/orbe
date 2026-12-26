import XCTest

@testable import Orbe

extension CompletionEngineTests {
  func testEngineBackslashBoundariesAndCommandDelimiters() throws {
    let h = try XCTUnwrap(
      EngineHarness(
        exec: { _ in "" },
        readdir: { _ in
          [
            (name: "my.txt", isDirectory: false),
            (name: "my file.txt", isDirectory: false),
            (name: "a;b.txt", isDirectory: false),
            (name: "a;b|c\nd.txt", isDirectory: false),
            (name: "foo.txt", isDirectory: false),
          ]
        }))

    let escapedSlash = h.completeResult("cat a\\\\ my")
    XCTAssertEqual(escapedSlash.replaceLength, 2)
    XCTAssertEqual(escapedSlash.query, "my")
    XCTAssertEqual(
      try apply("cat a\\\\ my", result: escapedSlash, choiceName: "my.txt", advance: true).buffer,
      "cat a\\\\ my.txt")

    let trailingSlash = h.completeResult("cat my\\")
    XCTAssertEqual(trailingSlash.replaceLength, 3)
    XCTAssertEqual(trailingSlash.query, "my")
    XCTAssertEqual(
      try apply("cat my\\", result: trailingSlash, choiceName: "my file.txt", advance: true)
        .buffer,
      "cat my\\ file.txt")

    let escapedSemi = h.completeResult("cat a\\;b")
    XCTAssertEqual(escapedSemi.replaceLength, 4)
    XCTAssertEqual(escapedSemi.query, "a;b")
    XCTAssertEqual(
      try apply("cat a\\;b", result: escapedSemi, choiceName: "a;b.txt", advance: true).buffer,
      "cat a\\;b.txt")

    let quotedDelim = h.completeResult("cat 'a;b|c\nd")
    XCTAssertEqual(quotedDelim.replaceLength, 8)
    XCTAssertEqual(
      try apply("cat 'a;b|c\nd", result: quotedDelim, choiceName: "a;b|c\nd.txt", advance: true)
        .buffer,
      "cat 'a;b|c\nd.txt'")

    let afterNewline = h.completeResult("echo a\ngit st")
    XCTAssertEqual(afterNewline.commandPath, ["git"])
    XCTAssertTrue(afterNewline.choices.contains { $0.value == "status" })

    let afterAndAnd = h.completeResult("echo 'a;b' && cat f")
    XCTAssertEqual(afterAndAnd.commandPath, ["cat"])
    XCTAssertEqual(
      try apply("echo 'a;b' && cat f", result: afterAndAnd, choiceName: "foo.txt", advance: true)
        .buffer,
      "echo 'a;b' && cat foo.txt")
  }

  func testEngineLineContinuationsEmojiAndOptionEqualsBoundaries() throws {
    let h = try XCTUnwrap(
      EngineHarness(
        exec: { _ in "" },
        access: { $0 == "/tmp" },
        readdir: { _ in
          [
            (name: "myfile.txt", isDirectory: false),
            (name: "file.txt", isDirectory: false),
            (name: "🚀 app.txt", isDirectory: false),
            (name: "a=b.txt", isDirectory: false),
          ]
        }))

    let cont = h.completeResult("cat my\\\nfi")
    XCTAssertEqual(cont.replaceLength, 6)
    XCTAssertEqual(cont.query, "myfi")
    XCTAssertEqual(
      try apply("cat my\\\nfi", result: cont, choiceName: "myfile.txt", advance: true).buffer,
      "cat myfile.txt")

    let contOutside = h.completeResult("cat \\\nfi")
    XCTAssertEqual(contOutside.replaceLength, 2)
    XCTAssertEqual(contOutside.query, "fi")
    XCTAssertEqual(
      try apply("cat \\\nfi", result: contOutside, choiceName: "file.txt", advance: true).buffer,
      "cat \\\nfile.txt")

    let contDouble = h.completeResult("cat \"my\\\nfi")
    XCTAssertEqual(contDouble.replaceLength, 7)
    XCTAssertEqual(contDouble.query, "myfi")
    XCTAssertEqual(
      try apply("cat \"my\\\nfi", result: contDouble, choiceName: "myfile.txt", advance: true)
        .buffer,
      "cat \"myfile.txt\"")

    let emoji = h.completeResult("cat '🚀 a")
    XCTAssertEqual(emoji.replaceLength, 4)
    let emojiTab = try apply("cat '🚀 a", result: emoji, choiceName: "🚀 app.txt", advance: true)
    XCTAssertEqual(emojiTab.buffer, "cat '🚀 app.txt'")
    XCTAssertEqual(emojiTab.cursor, emojiTab.buffer.unicodeScalars.count)

    let optEq = h.completeResult("ls --color='au")
    XCTAssertEqual(optEq.replaceLength, 3)
    XCTAssertEqual(optEq.query, "au")
    XCTAssertEqual(
      try apply("ls --color='au", result: optEq, choiceName: "auto", advance: true).buffer,
      "ls --color='auto' ")

    let emptyOptVal = h.completeResult("ls --color= -l")
    XCTAssertEqual(emptyOptVal.replaceLength, 2)
    XCTAssertEqual(emptyOptVal.choices.first { $0.value == "-l" }?.type, "option")

    let dashVal = h.completeResult("git commit --author=-a=b")
    XCTAssertEqual(dashVal.replaceLength, 4)
    XCTAssertEqual(dashVal.query, "-a=b")

    let plainEq = h.completeResult("cat a=b")
    XCTAssertEqual(plainEq.replaceLength, 3)
    XCTAssertEqual(plainEq.query, "a=b")
    XCTAssertEqual(
      try apply("cat a=b", result: plainEq, choiceName: "a=b.txt", advance: true).buffer,
      "cat a=b.txt")

    let quotedEq = h.completeResult("cat '/tmp/a=b")
    XCTAssertEqual(quotedEq.replaceLength, 9)
    XCTAssertEqual(quotedEq.query, "a=b")
    XCTAssertEqual(
      try apply("cat '/tmp/a=b", result: quotedEq, choiceName: "a=b.txt", advance: true).buffer,
      "cat '/tmp/a=b.txt'")
  }

  func testEngineCrLfIsNotLineContinuation() throws {
    let h = try XCTUnwrap(
      EngineHarness(
        exec: { _ in "" },
        readdir: { _ in [(name: "a\\\r\nb.txt", isDirectory: false)] }))

    let afterCr = h.completeResult("ls Icon\\\r\ngit st")
    XCTAssertEqual(afterCr.commandPath, ["git"])
    XCTAssertTrue(afterCr.choices.contains { $0.value == "status" })

    let inDouble = h.completeResult("cat \"a\\\r\nb")
    XCTAssertEqual(inDouble.query, "a\\\r\nb")
    XCTAssertEqual(inDouble.choices.map(\.value), ["a\\\r\nb.txt"])
  }
}
