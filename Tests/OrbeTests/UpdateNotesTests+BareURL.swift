import XCTest

@testable import Orbe

extension UpdateNotesTests {
  private struct ExpectedRun {
    let text: String
    let style: MarkdownInlineStyle
    let url: String?

    init(_ text: String, style: MarkdownInlineStyle = [], url: String? = nil) {
      self.text = text
      self.style = style
      self.url = url
    }
  }

  func testBareURLsCloseOuterFormattingBeforeAdjacentJapanese() throws {
    let path = "https://example.org/path"
    try assertRuns(
      "**\(path)**を参照", [ExpectedRun(path, style: .strong, url: path), ExpectedRun("を参照")])
    try assertRuns(
      "*\(path)*を参照", [ExpectedRun(path, style: .emphasis, url: path), ExpectedRun("を参照")])
    try assertRuns(
      "~~\(path)~~を参照",
      [ExpectedRun(path, style: .strikethrough, url: path), ExpectedRun("を参照")])
    try assertRuns(
      "**参考: \(path)**を参照",
      [
        ExpectedRun("参考: ", style: .strong),
        ExpectedRun(path, style: .strong, url: path),
        ExpectedRun("を参照"),
      ])
    try assertRuns(
      "_\(path)_。", [ExpectedRun(path, style: .emphasis, url: path), ExpectedRun("。")])
    try assertRuns(
      "**_\(path)_**。",
      [ExpectedRun(path, style: [.strong, .emphasis], url: path), ExpectedRun("。")])
    try assertRuns(
      "***\(path)***を参照",
      [ExpectedRun(path, style: [.strong, .emphasis], url: path), ExpectedRun("を参照")])
    try assertRuns(
      "~~**\(path)**~~。",
      [ExpectedRun(path, style: [.strong, .strikethrough], url: path), ExpectedRun("。")])
  }

  func testBareURLsPreserveInnerSymbolsAndTrackDelimiterState() throws {
    let py = "https://docs.python.org/3/library/__main__.html"
    try assertRuns(
      "**\(py)**を参照", [ExpectedRun(py, style: .strong, url: py), ExpectedRun("を参照")])
    try assertRuns(
      "**https://example.org/a*b**を参照",
      [
        ExpectedRun("https://example.org/a*b", style: .strong, url: "https://example.org/a*b"),
        ExpectedRun("を参照"),
      ])
    try assertRuns(
      "~~https://example.com/a~b~~を参照",
      [
        ExpectedRun(
          "https://example.com/a~b", style: .strikethrough, url: "https://example.com/a~b"),
        ExpectedRun("を参照"),
      ])
    try assertRuns(
      "**太字** https://example.com/a*b*c",
      [
        ExpectedRun("太字", style: .strong),
        ExpectedRun(" "),
        ExpectedRun("https://example.com/a*b*c", url: "https://example.com/a*b*c"),
      ])
    try assertRuns(
      "**https://example.org/a**https://example.org/b",
      [
        ExpectedRun("https://example.org/a", style: .strong, url: "https://example.org/a"),
        ExpectedRun("https://example.org/b", url: "https://example.org/b"),
      ])
    try assertRuns(
      "[**x](https://example.org/r) **https://example.org/c**を参照",
      [
        ExpectedRun("**x", url: "https://example.org/r"),
        ExpectedRun(" "),
        ExpectedRun("https://example.org/c", style: .strong, url: "https://example.org/c"),
        ExpectedRun("を参照"),
      ])
  }

  func testBareURLsSeparateAdjacentMarkdownLinksAndImages() throws {
    let docs = "https://example.org/docs"
    let guide = "https://docs.example/guide"
    let img = "https://example.org/a.png"
    try assertRuns(
      "\(docs)[詳細](\(guide))", [ExpectedRun(docs, url: docs), ExpectedRun("詳細", url: guide)])
    try assertRuns(
      "\(docs)![画像](\(img))", [ExpectedRun(docs, url: docs), ExpectedRun("![画像](\(img))")])
    try assertRuns(
      "\(docs)[詳細 説明](\(guide) \"補足\")",
      [ExpectedRun(docs, url: docs), ExpectedRun("詳細 説明", url: guide)])
    try assertRuns(
      "\(docs)[`code`](<\(guide)>)",
      [ExpectedRun(docs, url: docs), ExpectedRun("code", style: .code, url: guide)])
    try assertRuns(
      "\(docs)[![画像](\(img))](\(guide))",
      [ExpectedRun(docs, url: docs), ExpectedRun("![画像](\(img))", url: guide)])
    try assertRuns(
      "\(docs)[詳細][ref]\n\n[ref]: \(guide)",
      [ExpectedRun(docs, url: docs), ExpectedRun("詳細", url: guide)])
    try assertRuns(
      "\(docs)[ref][]\n\n[ref]: \(guide)",
      [ExpectedRun(docs, url: docs), ExpectedRun("ref", url: guide)])
    try assertRuns(
      "\(docs)[ref]\n\n[ref]: \(guide)",
      [ExpectedRun(docs, url: docs), ExpectedRun("ref", url: guide)])
    let query = "https://example.org/search?a[0]=1&b"
    try assertRuns(
      "\(query)[詳細](\(guide))", [ExpectedRun(query, url: query), ExpectedRun("詳細", url: guide)])
    let brackets =
      "http://[::1]:8080/a https://example.org/search?a[0]=1 "
      + "https://example.org/search?matrix[0][1]=5"
    XCTAssertEqual(
      try firstParagraphRuns(markdown: brackets).filter { $0.link != nil }.map(\.text),
      [
        "http://[::1]:8080/a",
        "https://example.org/search?a[0]=1",
        "https://example.org/search?matrix[0][1]=5",
      ])
  }

  func testBareURLsPreserveEscapesAndHardLineBreaks() throws {
    let a = "https://example.org/a"
    try assertRuns("\(a)\\\n次行", [ExpectedRun(a, url: a), ExpectedRun("\n次行")])
    try assertRuns(
      "\(a)\\\\\n次行", [ExpectedRun("\(a)\\", url: "\(a)\\"), ExpectedRun(" 次行")])
    try assertRuns(
      "https://example.org/a\\_b", [ExpectedRun("https://example.org/a_b", url: "\(a)_b")])
    try assertRuns(
      "**https://example.org/a\\*b**を参照",
      [ExpectedRun("\(a)*b", style: .strong, url: "\(a)*b"), ExpectedRun("を参照")])
    try assertRuns(
      "**https://example.org/a\\***", [ExpectedRun("\(a)*", style: .strong, url: "\(a)*")])
    try assertRuns(
      "\(a)\\. \(a)\\<b https\\://example.com",
      [
        ExpectedRun(a, url: a),
        ExpectedRun(". "),
        ExpectedRun(a, url: a),
        ExpectedRun("<b https://example.com"),
      ])
  }

  func testBareURLsTrimOnlyRealHTMLEntitiesAtEnd() throws {
    let a = "https://example.org/a"
    let dl = "https://example.org/download?format=csv&download"
    try assertRuns("\(dl);", [ExpectedRun(dl, url: dl), ExpectedRun(";")])
    try assertRuns(
      "\(a)&#62; \(a)&#x3E; \(a)&gt; \(a)&frac12;",
      [
        ExpectedRun(a, url: a), ExpectedRun("> "),
        ExpectedRun(a, url: a), ExpectedRun("> "),
        ExpectedRun(a, url: a), ExpectedRun("> "),
        ExpectedRun(a, url: a), ExpectedRun("½"),
      ])
    try assertRuns(
      "\(a)\\&gt; https://example.com/?a=1&copy;=2",
      [
        ExpectedRun("\(a)&gt", url: "\(a)&gt"),
        ExpectedRun("; "),
        ExpectedRun("https://example.com/?a=1&copy;=2", url: "https://example.com/?a=1&copy;=2"),
      ])
  }

  func testBareURLsHandleManyJapaneseDelimitedEntriesConcurrently() throws {
    let line = String(repeating: "https://example.org/a、", count: 2_000)
    let group = DispatchGroup()
    let lock = NSLock()
    var counts: [Int] = []
    for _ in 0..<4 {
      group.enter()
      DispatchQueue.global(qos: .userInitiated).async {
        let notes = UpdateNotes(markdown: line)
        let linkedCount: Int
        if case .paragraph(let runs)? = notes.sections.first?.blocks.first {
          linkedCount = runs.filter { $0.link != nil }.count
        } else {
          linkedCount = 0
        }
        lock.lock()
        counts.append(linkedCount)
        lock.unlock()
        group.leave()
      }
    }
    group.wait()
    XCTAssertEqual(counts, [2_000, 2_000, 2_000, 2_000])
  }

  private func firstParagraphRuns(
    markdown: String, file: StaticString = #filePath, line: UInt = #line
  ) throws -> [MarkdownInlineRun<URL>] {
    let blocks = try XCTUnwrap(
      UpdateNotes(markdown: markdown).sections.first?.blocks, file: file, line: line)
    guard case .paragraph(let runs)? = blocks.first else {
      XCTFail("段落が生成されていない: \(markdown)", file: file, line: line)
      return []
    }
    return runs
  }

  private func assertRuns(
    _ markdown: String,
    _ expected: [ExpectedRun],
    file: StaticString = #filePath,
    line: UInt = #line
  ) throws {
    let actual = try firstParagraphRuns(markdown: markdown, file: file, line: line)
    let expectedRuns = try expected.map { item in
      let url = try item.url.map {
        try XCTUnwrap(URL(string: $0, encodingInvalidCharacters: true), file: file, line: line)
      }
      return MarkdownInlineRun(item.text, style: item.style, link: url)
    }
    XCTAssertEqual(actual, expectedRuns, markdown, file: file, line: line)
  }
}
