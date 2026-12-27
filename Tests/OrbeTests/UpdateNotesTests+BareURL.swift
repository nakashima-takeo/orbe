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
      "~\(path)~を参照",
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
    try assertRuns(
      "**https://example.org/a**https://example.org/b",
      [
        ExpectedRun("https://example.org/a", style: .strong, url: "https://example.org/a"),
        ExpectedRun("https://example.org/b", url: "https://example.org/b"),
      ])
  }

  func testBareURLsSeparateAdjacentMarkdownLinksAndImages() throws {
    let docs = "https://example.org/docs"
    let guide = "https://docs.example/guide"
    let img = "https://example.org/a.png"
    try assertRuns(
      "\(docs)[詳細](\(guide))", [ExpectedRun(docs, url: docs), ExpectedRun("詳細", url: guide)])
    try assertRuns(
      "\(docs)[詳細](https://docs.example/Foo_(bar))",
      [
        ExpectedRun(docs, url: docs),
        ExpectedRun("詳細", url: "https://docs.example/Foo_(bar)"),
      ])
    try assertRuns(
      "\(docs)[詳細](https://docs.example/Foo_(bar)",
      [
        ExpectedRun(
          "\(docs)[詳細](https://docs.example/Foo_(bar)",
          url: "\(docs)[詳細](https://docs.example/Foo_(bar)")
      ])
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
    try assertAdjacentReferenceLinksAndBracketBoundaries(docs: docs, guide: guide)
  }

  private func assertAdjacentReferenceLinksAndBracketBoundaries(
    docs: String, guide: String
  ) throws {
    try assertRuns(
      "\(docs)[詳細][ref]\n\n[ref]: \(guide)",
      [ExpectedRun(docs, url: docs), ExpectedRun("詳細", url: guide)])
    try assertRuns(
      "\(docs)[ref][]\n\n[ref]: \(guide)",
      [ExpectedRun(docs, url: docs), ExpectedRun("ref", url: guide)])
    try assertRuns(
      "\(docs)[ref]\n\n[ref]: \(guide)",
      [ExpectedRun(docs, url: docs), ExpectedRun("ref", url: guide)])
    try assertRuns(
      "\(docs)[ref][missing]\n\n[ref]: \(guide)",
      [ExpectedRun("\(docs)[ref][missing]", url: "\(docs)[ref][missing]")])
    try assertRuns(
      "\(docs)![未定義]",
      [ExpectedRun("\(docs)![未定義]", url: "\(docs)![未定義]")])
    try assertRuns(
      "\(docs)[A](\(guide)) https://example.org/next[B](\(guide))",
      [
        ExpectedRun(docs, url: docs),
        ExpectedRun("A", url: guide),
        ExpectedRun(" "),
        ExpectedRun("https://example.org/next", url: "https://example.org/next"),
        ExpectedRun("B", url: guide),
      ])
    try assertRuns(
      "\(docs)[詳細](\(guide))\n\nhttps://example.org/item[0]=1",
      [ExpectedRun("https://example.org/item[0]=1", url: "https://example.org/item[0]=1")],
      paragraphIndex: 1)
    let query = "https://example.org/search?a[0]=1&b"
    try assertRuns(
      "\(query)[詳細](\(guide))", [ExpectedRun(query, url: query), ExpectedRun("詳細", url: guide)])
    let brackets =
      "http://[::1]:8080/a https://example.org/search?a[0]=1 "
      + "https://example.org/search?matrix[0][1]=5"
    XCTAssertEqual(
      try paragraphRuns(markdown: brackets).filter { $0.link != nil }.map(\.text),
      [
        "http://[::1]:8080/a",
        "https://example.org/search?a[0]=1",
        "https://example.org/search?matrix[0][1]=5",
      ])
  }

  func testImageAltLinksDoNotOverrideOuterLinkOrCreateLinks() throws {
    try assertRuns(
      "[![<https://a.example>](img)](https://b.example)",
      [ExpectedRun("![https://a.example](img)", url: "https://b.example")])
    try assertRuns(
      "![<https://a.example>](img)",
      [ExpectedRun("![https://a.example](img)")])
    try assertRuns(
      "![<mailto:a@example.org>](img)",
      [ExpectedRun("![mailto:a@example.org](img)")])
    try assertRuns(
      "![[内側](https://a.example)](img)",
      [ExpectedRun("![内側](img)")])
    try assertRuns(
      "[![<https://a.example>](img)](javascript:alert(1))",
      [ExpectedRun("![https://a.example](img)")])
    try assertRuns(
      "[![**<https://a.example>**](img)](https://b.example)",
      [
        ExpectedRun("![", url: "https://b.example"),
        ExpectedRun("https://a.example", style: .strong, url: "https://b.example"),
        ExpectedRun("](img)", url: "https://b.example"),
      ])
  }

  func testNestedAutolinksPreserveOuterLinkOrPlainText() throws {
    try assertRuns(
      "[<https://a.example>](https://b.example)",
      [ExpectedRun("https://a.example", url: "https://b.example")])
    try assertRuns(
      "[<https://a.example>](javascript:alert(1))",
      [ExpectedRun("https://a.example")])
    try assertRuns(
      "[前 <https://a.example> 後](https://b.example)",
      [ExpectedRun("前 https://a.example 後", url: "https://b.example")])
    try assertRuns(
      "[前 <https://a.example> 後](javascript:alert(1))",
      [ExpectedRun("前 https://a.example 後")])
    try assertRuns(
      "[**<https://a.example>**](https://b.example)",
      [ExpectedRun("https://a.example", style: .strong, url: "https://b.example")])
    try assertRuns(
      "[<mailto:a@example.org>](https://b.example)",
      [ExpectedRun("mailto:a@example.org", url: "https://b.example")])
    try assertRuns(
      "[<mailto:a@example.org>](javascript:alert(1))",
      [ExpectedRun("mailto:a@example.org")])
  }

  func testBareURLsAcrossStrippedHTMLCommentsMatchDisplayText() throws {
    let full = "https://example.com.jp/releases"
    let base = "https://example.com"
    try assertRuns(
      "https://example.com<!-- note -->.jp/releases",
      [ExpectedRun(full, url: full)])
    try assertRuns(
      "https://example.com<!-- a -->.jp<!-- b -->/releases",
      [ExpectedRun(full, url: full)])
    try assertRuns(
      "https://example.com<!-- note -->",
      [ExpectedRun(base, url: base)])
    try assertRuns(
      "参照: <!-- note -->https://example.com",
      [ExpectedRun("参照: "), ExpectedRun(base, url: base)])
    try assertRuns(
      "**<!-- note -->https://example.com**",
      [ExpectedRun(base, style: .strong, url: base)])
    try assertRuns(
      "https://example.com<b>.jp",
      [ExpectedRun(base, url: base), ExpectedRun("<b>.jp")])
    try assertRuns(
      "https://example.com<!-- note --><b>.jp",
      [ExpectedRun(base, url: base), ExpectedRun("<b>.jp")])
    try assertRuns(
      "**https://example.com<!-- note -->.jp/releases**",
      [ExpectedRun(full, style: .strong, url: full)])
    try assertRuns(
      "https://example.com<!-- note -->[詳細](https://docs.example/guide)",
      [ExpectedRun(base, url: base), ExpectedRun("詳細", url: "https://docs.example/guide")])
    try assertRuns(
      "![https://img.example<!-- note -->/a.png](img)",
      [ExpectedRun("![https://img.example/a.png](img)")])
    try assertRuns(
      "[https://inner.example<!-- note -->/a](https://outer.example)",
      [ExpectedRun("https://inner.example/a", url: "https://outer.example")])
    try assertRuns(
      "前 <img src=\"https://example.com/a.png\"> 後",
      [ExpectedRun("前 <img src=\"https://example.com/a.png\"> 後")])
    let tableNotes = UpdateNotes(
      markdown: "| https://example.com<!-- note -->.jp/releases |\n| --- |\n| 値 |")
    guard case .table(let table)? = tableNotes.sections.first?.blocks.first else {
      return XCTFail("表が生成されていない")
    }
    XCTAssertEqual(
      table.headers.first,
      [MarkdownInlineRun(full, link: try XCTUnwrap(URL(string: full)))])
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
      "(\(a)\\))", [ExpectedRun("("), ExpectedRun(a, url: a), ExpectedRun("))")])
    try assertRuns(
      "\(a)\\. \(a)\\<b",
      [
        ExpectedRun(a, url: a),
        ExpectedRun(". "),
        ExpectedRun(a, url: a),
        ExpectedRun("<b"),
      ])
  }

  func testBareURLsHandleHTMLEntitiesAndNonEntities() throws {
    let a = "https://example.org/a"
    let dl = "https://example.org/download?format=csv&download"
    try assertRuns("\(dl);", [ExpectedRun(dl, url: dl), ExpectedRun(";")])
    try assertRuns(
      "\(a)&#62; \(a)&#x3E; \(a)&gt;",
      [
        ExpectedRun(a, url: a), ExpectedRun("> "),
        ExpectedRun(a, url: a), ExpectedRun("> "),
        ExpectedRun(a, url: a), ExpectedRun(">"),
      ])
    try assertRuns("\(a)&gt;;", [ExpectedRun(a, url: a), ExpectedRun(">;")])
    try assertRuns(
      "**\(a)&gt;**", [ExpectedRun(a, style: .strong, url: a), ExpectedRun(">", style: .strong)])
    try assertRuns(
      "\(a)\\&gt;",
      [
        ExpectedRun("\(a)&gt", url: "\(a)&gt"),
        ExpectedRun(";"),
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

  func testBareFileURLsDoNotLeakEmbeddedWebOrMailtoLinks() throws {
    try assertRuns(
      "file:///tmp/mailto:team@example.com",
      [ExpectedRun("file:///tmp/mailto:team@example.com")])
    try assertRuns(
      "file:///tmp/report.html?next=https://example.org",
      [ExpectedRun("file:///tmp/report.html?next=https://example.org")])
    try assertRuns(
      "file://localhost?next=https://example.org",
      [ExpectedRun("file://localhost?next=https://example.org")])
    try assertRuns(
      "file://remote（検証）/docs/a.html?next=https://example.org",
      [ExpectedRun("file://remote（検証）/docs/a.html?next=https://example.org")])
    try assertRuns(
      "file://remote（東京、大阪）/a?next=https://example.org",
      [ExpectedRun("file://remote（東京、大阪）/a?next=https://example.org")])
    try assertRuns(
      "file:///tmp/a.txt と https://example.org/a",
      [
        ExpectedRun("file:///tmp/a.txt と "),
        ExpectedRun("https://example.org/a", url: "https://example.org/a"),
      ])
    try assertRuns(
      "file://（例:https://example.org/a）",
      [
        ExpectedRun("file://（例:"),
        ExpectedRun("https://example.org/a", url: "https://example.org/a"),
        ExpectedRun("）"),
      ])
    try assertRuns(
      "mailto:の説明はhttps://example.org/docs",
      [
        ExpectedRun("mailto:の説明は"),
        ExpectedRun("https://example.org/docs", url: "https://example.org/docs"),
      ])
    try assertRuns(
      "mailto:help@example.org(https://example.org/help)",
      [
        ExpectedRun("mailto:help@example.org", url: "mailto:help@example.org"),
        ExpectedRun("("),
        ExpectedRun("https://example.org/help", url: "https://example.org/help"),
        ExpectedRun(")"),
      ])
    try assertRuns(
      "file://（例：/tmp/a）と「https://example.org」",
      [
        ExpectedRun("file://（例：/tmp/a）と「"),
        ExpectedRun("https://example.org", url: "https://example.org"),
        ExpectedRun("」"),
      ])
    try assertRuns(
      "mailto:a@example.org,admin@mailto: 詳細",
      [
        ExpectedRun("mailto:a@example.org,admin@mailto", url: "mailto:a@example.org,admin@mailto"),
        ExpectedRun(": 詳細"),
      ])
  }

  private func paragraphRuns(
    markdown: String,
    at index: Int = 0,
    file: StaticString = #filePath,
    line: UInt = #line
  ) throws -> [MarkdownInlineRun<URL>] {
    let blocks = try XCTUnwrap(
      UpdateNotes(markdown: markdown).sections.first?.blocks, file: file, line: line)
    guard blocks.indices.contains(index), case .paragraph(let runs) = blocks[index] else {
      XCTFail("段落 \(index) が生成されていない: \(markdown)", file: file, line: line)
      return []
    }
    return runs
  }

  private func assertRuns(
    _ markdown: String,
    _ expected: [ExpectedRun],
    paragraphIndex: Int = 0,
    file: StaticString = #filePath,
    line: UInt = #line
  ) throws {
    let actual = try paragraphRuns(
      markdown: markdown, at: paragraphIndex, file: file, line: line)
    let expectedRuns = try expected.map { item in
      let url = try item.url.map {
        try XCTUnwrap(URL(string: $0, encodingInvalidCharacters: true), file: file, line: line)
      }
      return MarkdownInlineRun(item.text, style: item.style, link: url)
    }
    XCTAssertEqual(actual, expectedRuns, markdown, file: file, line: line)
  }
}
