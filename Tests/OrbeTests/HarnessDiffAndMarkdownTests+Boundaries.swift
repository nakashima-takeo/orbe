import AppKit
import SwiftUI
import XCTest

@testable import Orbe

extension HarnessDiffAndMarkdownTests {
  func testDiffBuilderPureDeletionLineShiftAndTrailingContextCutoff() {
    let oldText =
      ["keep0", "del1", "del2", "m1", "m2", "skip", "m3", "m4", "oldTail", "t1", "t2", "t3"]
      .joined(separator: "\n") + "\n"
    let newText =
      ["keep0", "m1", "m2", "skip", "m3", "m4", "newTail", "t1", "t2", "t3"]
      .joined(separator: "\n") + "\n"

    let diff = HarnessDiffBuilder.build(oldText: oldText, newText: newText, contextLines: 2)
    XCTAssertEqual(diff.removedCount, 3)
    XCTAssertEqual(diff.addedCount, 1)
    XCTAssertEqual(
      diff.rows,
      [
        .context(lineNumber: 1, text: "keep0"),
        .removed(lineNumber: 2, text: "del1"),
        .removed(lineNumber: 3, text: "del2"),
        .context(lineNumber: 2, text: "m1"),
        .context(lineNumber: 3, text: "m2"),
        .hunkSeparator(skippedLines: 1),
        .context(lineNumber: 5, text: "m3"),
        .context(lineNumber: 6, text: "m4"),
        .removed(lineNumber: 9, text: "oldTail"),
        .added(lineNumber: 7, text: "newTail"),
        .context(lineNumber: 8, text: "t1"),
        .context(lineNumber: 9, text: "t2"),
      ],
      "純削除後の行ズレ座標・後続ハンク行番号・末尾 2 行打ち切り（t3 非出力）を正確に保つ")
  }

  func testDiffBuilderHandlesCRLFNewEditedAndMixedLineEndings() {
    let newCRLF = HarnessDiffBuilder.build(oldText: nil, newText: "first\r\nsecond\r\n")
    XCTAssertEqual(newCRLF.addedCount, 2, "新規 CRLF ファイルが 1 行に潰れない")
    XCTAssertEqual(
      newCRLF.rows,
      [.added(lineNumber: 1, text: "first"), .added(lineNumber: 2, text: "second")])

    let oldCRLF = "l1\r\nl2\r\nl3\r\nl4\r\nl5\r\n"
    let editedCRLF = "l1\r\nl2\r\nl3\r\nl4-edited\r\nl5\r\n"
    let edited = HarnessDiffBuilder.build(oldText: oldCRLF, newText: editedCRLF, contextLines: 1)
    XCTAssertEqual(edited.removedCount, 1)
    XCTAssertEqual(edited.addedCount, 1)
    XCTAssertEqual(
      edited.rows,
      [
        .context(lineNumber: 3, text: "l3"),
        .removed(lineNumber: 4, text: "l4"),
        .added(lineNumber: 4, text: "l4-edited"),
        .context(lineNumber: 5, text: "l5"),
      ],
      "4 行目以降の CRLF 編集が空 diff にならず正確な行番号・内容で出力される")

    let oldMixed = "a\r\nb\nc\r\nd\n"
    let newMixed = "a\r\nb\nc-new\r\nd\n"
    let mixed = HarnessDiffBuilder.build(oldText: oldMixed, newText: newMixed, contextLines: 1)
    XCTAssertEqual(
      mixed.rows,
      [
        .context(lineNumber: 2, text: "b"),
        .removed(lineNumber: 3, text: "c"),
        .added(lineNumber: 3, text: "c-new"),
        .context(lineNumber: 4, text: "d"),
      ],
      "CRLF/LF 混在ファイルでも行ズレせず行末 \\r を残さない")
  }

  func testDiffBuilderEnforcesInputCapsScalarLimitAndVisualEscaping() {
    let overBytes = String(repeating: "x", count: HarnessDiffMetrics.maxInputBytes + 1)
    XCTAssertEqual(HarnessDiffBuilder.build(oldText: nil, newText: overBytes), .inputTooLarge)
    let halfOver = String(repeating: "x", count: HarnessDiffMetrics.maxInputBytes / 2 + 1)
    XCTAssertEqual(
      HarnessDiffBuilder.build(oldText: halfOver, newText: halfOver + "y"), .inputTooLarge)

    let overLines = String(repeating: "a\n", count: HarnessDiffMetrics.maxInputLines + 1)
    XCTAssertEqual(HarnessDiffBuilder.build(oldText: nil, newText: overLines), .inputTooLarge)
    let exactLines = String(repeating: "a\n", count: HarnessDiffMetrics.maxInputLines)
    let atCap = HarnessDiffBuilder.build(oldText: nil, newText: exactLines)
    XCTAssertFalse(atCap.isInputTooLarge)
    XCTAssertEqual(atCap.addedCount, HarnessDiffMetrics.maxInputLines)
    XCTAssertEqual(atCap.rows.count, HarnessDiffBuilder.defaultMaxDisplayRows)

    let exactScalars = String(repeating: "a", count: HarnessDiffBuilder.maxLineScalars)
    XCTAssertEqual(
      HarnessDiffBuilder.build(oldText: nil, newText: exactScalars).rows,
      [.added(lineNumber: 1, text: exactScalars)])
    XCTAssertEqual(
      HarnessDiffBuilder.build(oldText: nil, newText: exactScalars + "Z").rows,
      [.added(lineNumber: 1, text: exactScalars + "…")])
    let nearBoundary = String(repeating: "a", count: HarnessDiffBuilder.maxLineScalars - 5)
    XCTAssertEqual(
      HarnessDiffBuilder.build(oldText: nil, newText: nearBoundary + "\u{202E}tail").rows,
      [.added(lineNumber: 1, text: nearBoundary + "…")],
      "エスケープ文字列が上限を跨ぐ場合は途中出力せず … で打ち切る")

    let dirty = "a\u{202E}b\u{0007}c\rd\u{2028}e\u{2029}f\u{0085}g\u{E0001}h\ti\n"
    let expected =
      "a\\u{202E}b\\u{0007}c\\u{000D}d\\u{2028}e\\u{2029}f\\u{0085}g\\u{E0001}h\ti"
    XCTAssertEqual(
      HarnessDiffBuilder.build(oldText: nil, newText: dirty).rows,
      [.added(lineNumber: 1, text: expected)])
  }

  func testHarnessStreamFootnoteProtectionOutsideCodeAndNoBackslashInsideCode() {
    let outside = """
      [^1]: 日本語注釈

      > [^2]: https://example.com/path
      >
      > > [^3]: /usr/local/bin/orbe

      - [^4]: リスト内の注釈

      1. [^5]: 番号付き注釈

      本文[^1][^2]
      """
    let outsideTexts = collectParagraphTexts(in: HarnessMarkdown.blocks(outside))
    XCTAssertEqual(
      outsideTexts,
      [
        "[^1]: 日本語注釈",
        "[^2]: https://example.com/path",
        "[^3]: /usr/local/bin/orbe",
        "[^4]: リスト内の注釈",
        "[^5]: 番号付き注釈",
        "本文[^1][^2]",
      ],
      "行頭・引用・リスト内の空白なし脚注定義が消失せず参照も欠損しない")

    let fencedAndIndented = """
      ```
      [^1]: https://example.com/backtick
      ```

      ~~~
      [^2]: 日本語チルダ
      ~~~

      > ```
      > [^3]: /quoted/fence/path
      > ```

      > ```
      > inside-unclosed
      [^4]: 引用終了後の保護

          [^5]: https://example.com/indented
      """
    let codeBlocks = HarnessMarkdown.blocks(fencedAndIndented)
    let codeTexts = collectCodeBlocks(in: codeBlocks)
    let textParagraphs = collectParagraphTexts(in: codeBlocks)
    XCTAssertEqual(
      codeTexts,
      [
        "[^1]: https://example.com/backtick",
        "[^2]: 日本語チルダ",
        "[^3]: /quoted/fence/path",
        "inside-unclosed",
        "[^5]: https://example.com/indented",
      ],
      "バッククォート・チルダ・引用内フェンスおよび 4 スペースコード内にバックスラッシュを混入しない")
    XCTAssertTrue(
      textParagraphs.contains("[^4]: 引用終了後の保護"),
      "引用脱出でフェンスが閉じた後の行頭脚注定義は保護されて残る")
  }

  func testDiffBlockViewPreviewNoticeOmitsCommandEAndKeeps500ScalarPath() throws {
    let en = LocalizationStore(language: .en)
    let longPath = String(repeating: "a", count: 340) + "/tail-file.swift"
    let truncatedOne = HarnessDiffResult(
      rows: [.added(lineNumber: 1, text: "x")], addedCount: 2, removedCount: 0,
      truncatedRowCount: 1)
    let truncatedTwo = HarnessDiffResult(
      rows: [.added(lineNumber: 1, text: "x")], addedCount: 3, removedCount: 0,
      truncatedRowCount: 2)

    let previewOne = try renderedDiffBlockStrings(
      path: longPath, result: truncatedOne, isApplied: false, localization: en)
    XCTAssertTrue(previewOne.contains(longPath), "201〜500 スカラのパスを 200 スカラで切らない: \(previewOne)")
    XCTAssertTrue(previewOne.contains("1 more line omitted."), "got: \(previewOne)")
    XCTAssertFalse(previewOne.contains { $0.contains("⌘E") })

    let previewTwo = try renderedDiffBlockStrings(
      path: "p.swift", result: truncatedTwo, isApplied: false, localization: en)
    XCTAssertTrue(previewTwo.contains("2 more lines omitted."))
    XCTAssertFalse(previewTwo.contains { $0.contains("⌘E") })

    let previewLarge = try renderedDiffBlockStrings(
      path: "p.swift", result: .inputTooLarge, isApplied: false, localization: en)
    XCTAssertTrue(previewLarge.contains("Diff is too large to display inline."))
    XCTAssertFalse(previewLarge.contains { $0.contains("⌘E") })

    let editorOne = try renderedDiffBlockStrings(
      path: "p.swift", result: truncatedOne, isApplied: true, localization: en)
    XCTAssertTrue(editorOne.contains("1 more line omitted. Press ⌘E to view the full diff."))
    let editorLarge = try renderedDiffBlockStrings(
      path: "p.swift", result: .inputTooLarge, isApplied: true, localization: en)
    let expectedLarge =
      "Diff is too large to display inline. Open in the editor (⌘E) to inspect."
    XCTAssertTrue(editorLarge.contains(expectedLarge))

    let truncatedEmpty = try renderedDiffBlockStrings(
      path: "single.txt", result: .empty, isApplied: false, isTruncatedSource: true,
      localization: en)
    XCTAssertTrue(truncatedEmpty.contains("Diff is too large to display inline."))
    XCTAssertFalse(truncatedEmpty.contains("No changes."))
    XCTAssertFalse(truncatedEmpty.contains { $0.contains("⌘E") })

    let plainEmpty = try renderedDiffBlockStrings(
      path: "same.txt", result: .empty, isApplied: false, isTruncatedSource: false,
      localization: en)
    XCTAssertTrue(plainEmpty.contains("No changes."))
    XCTAssertFalse(plainEmpty.contains("Diff is too large to display inline."))

    let rawPath = " README\u{001B}]0;evil\u{0007}\u{FFFC}.md "
    let edgeSpacePreview = try renderedDiffBlockStrings(
      path: rawPath, result: truncatedOne, isApplied: false, localization: en)
    XCTAssertTrue(
      edgeSpacePreview.contains("\\u{0020}README\\u{001B}]0;evil\\u{0007}\\u{FFFC}.md\\u{0020}"),
      "got: \(edgeSpacePreview)")
    let edgeSpaceEditor = try renderedDiffBlockStrings(
      path: rawPath, result: truncatedOne, isApplied: true, localization: en)
    XCTAssertTrue(edgeSpaceEditor.contains("README.md"), "got: \(edgeSpaceEditor)")
    XCTAssertFalse(edgeSpaceEditor.contains { $0.contains("\\u{0020}") || $0.contains("\u{001B}") })
  }

  private func renderedDiffBlockStrings(
    path: String,
    result: HarnessDiffResult,
    isApplied: Bool,
    isTruncatedSource: Bool = false,
    localization: LocalizationStore
  ) throws -> [String] {
    enableSwiftUIAccessibility()
    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 640, height: 240),
      styleMask: [.borderless], backing: .buffered, defer: false)
    let hosting = NSHostingView(
      rootView: HarnessDiffBlockView(
        path: path,
        result: result,
        link: isApplied
          ? HarnessDiffLink(
            source: HarnessDiffSource(path: path, newText: ""),
            files: HarnessFileLinkContext(
              model: .preview(screenMode: .stream(banner: nil)), scope: HarnessFileReferenceScope())
          )
          : nil,
        isTruncatedSource: isTruncatedSource
      )
      .frame(width: 640)
      .environment(\.localization, localization)
    )
    window.contentView = hosting
    defer { window.contentView = nil }
    hosting.layoutSubtreeIfNeeded()
    let buttons = try accessibilityNodes(in: window).filter { $0.role == .button }
    return try accessibilityStaticTexts(in: window)
      + buttons.flatMap { [$0.label, $0.title].compactMap { $0 } }
  }

  func assertNestedInvalidAndImageAltLinkSuppression() throws {
    let imageAlt = HarnessMarkdown.blocks(
      "![https://img.example/alt と Sources/a.swift と `Sources/b.swift`](https://img.example/a.png)"
    )
    guard case .paragraph(let altRuns)? = imageAlt.first else { return XCTFail("段落でない") }
    XCTAssertTrue(
      altRuns.allSatisfy { $0.link == nil },
      "画像 alt 内の裸 URL・ローカルパス・インラインコードは自動リンク化しない")

    let nested = HarnessMarkdown.blocks("[https://inner.example](https://outer.example)")
    guard case .paragraph(let nestedRuns)? = nested.first else { return XCTFail("段落でない") }
    let outer = try XCTUnwrap(URL(string: "https://outer.example"))
    XCTAssertEqual(
      nestedRuns,
      [
        HarnessMarkdownInlineRun(
          "https://inner.example", link: HarnessMarkdownLinkSpan(link: .web(outer), id: 0))
      ])

    let invalidLink = HarnessMarkdown.blocks(
      "[https://inner.example と Sources/a.swift と `Sources/b.swift`](javascript:alert(1))")
    XCTAssertEqual(
      invalidLink,
      [
        .paragraph(runs: [
          HarnessMarkdownInlineRun("https://inner.example と Sources/a.swift と ", link: nil),
          HarnessMarkdownInlineRun("Sources/b.swift", style: .code, link: nil),
        ])
      ],
      "無効リンク内では本文の裸 URL・ローカルパスおよびインラインコードの自動リンク化を抑止する")

    let adjacent = HarnessMarkdown.blocks(
      "**https://example.org/p**を参照 https://example.org/docs[詳細](https://docs.example/guide) "
        + "https://example.org/a\\_b https://example.org/a&#62; "
        + "https://example.org/download?format=csv&download;")
    guard case .paragraph(let adjRuns)? = adjacent.first else { return XCTFail("段落でない") }
    let adjLinked = adjRuns.compactMap { run in
      run.link?.link.webURLString.map { (run.text, run.style, $0) }
    }
    XCTAssertEqual(
      adjLinked.map(\.0),
      [
        "https://example.org/p", "https://example.org/docs", "詳細",
        "https://example.org/a_b", "https://example.org/a",
        "https://example.org/download?format=csv&download",
      ])
    XCTAssertEqual(adjLinked.first?.1, [.strong])
    XCTAssertEqual(
      adjLinked.map(\.2),
      [
        "https://example.org/p", "https://example.org/docs", "https://docs.example/guide",
        "https://example.org/a_b", "https://example.org/a",
        "https://example.org/download?format=csv&download",
      ])
    XCTAssertTrue(adjRuns.plainText.contains("https://example.org/a> "))
    try assertImageAltLinkNodeSuppression()
    try assertNestedAutolinkSuppression()
  }

  private func assertImageAltLinkNodeSuppression() throws {
    let outer = try XCTUnwrap(URL(string: "https://b.example"))
    XCTAssertEqual(
      HarnessMarkdown.blocks("[![<https://a.example>](img)](https://b.example)"),
      [
        .paragraph(runs: [
          HarnessMarkdownInlineRun(
            "![https://a.example](img)", link: HarnessMarkdownLinkSpan(link: .web(outer), id: 0))
        ])
      ],
      "画像 alt 内の自動リンクは外側リンクを上書きせず同一リンク ID を維持する")
    XCTAssertEqual(
      HarnessMarkdown.blocks("![<https://a.example>](img)"),
      [.paragraph(runs: [HarnessMarkdownInlineRun("![https://a.example](img)")])],
      "画像 alt 内の自動リンクは平文のままリンク化しない")
    XCTAssertEqual(
      HarnessMarkdown.blocks("![[内側](https://a.example)](img)"),
      [.paragraph(runs: [HarnessMarkdownInlineRun("![内側](img)")])],
      "画像 alt 内の明示リンクも平文のままリンク化しない")

    let merged = try XCTUnwrap(URL(string: "https://example.com.jp/releases"))
    XCTAssertEqual(
      HarnessMarkdown.blocks("https://example.com<!-- note -->.jp/releases"),
      [
        .paragraph(runs: [
          HarnessMarkdownInlineRun(
            "https://example.com.jp/releases",
            link: HarnessMarkdownLinkSpan(link: .web(merged), id: 0))
        ])
      ],
      "HTML コメント除去で分断された裸 URL は結合後の文字列から 1 つのリンクとして検出する")
    let base = try XCTUnwrap(URL(string: "https://example.com"))
    XCTAssertEqual(
      HarnessMarkdown.blocks("https://example.com<b>.jp"),
      [
        .paragraph(runs: [
          HarnessMarkdownInlineRun(
            "https://example.com", link: HarnessMarkdownLinkSpan(link: .web(base), id: 0)),
          HarnessMarkdownInlineRun("<b>.jp"),
        ])
      ],
      "通常 HTML タグは終端として扱い URL と後続平文を一致させる")
  }

  private func assertNestedAutolinkSuppression() throws {
    let outer = try XCTUnwrap(URL(string: "https://b.example"))
    let span = HarnessMarkdownLinkSpan(link: .web(outer), id: 0)
    func expect(_ markdown: String, _ text: String, _ link: HarnessMarkdownLinkSpan? = nil) {
      let run = HarnessMarkdownInlineRun(text, link: link)
      XCTAssertEqual(HarnessMarkdown.blocks(markdown), [.paragraph(runs: [run])], markdown)
    }
    expect("[<https://a.example>](https://b.example)", "https://a.example", span)
    expect("[<https://a.example>](javascript:alert(1))", "https://a.example")
    expect("[前 <https://a.example> 後](https://b.example)", "前 https://a.example 後", span)
    expect("[前 <https://a.example> 後](javascript:alert(1))", "前 https://a.example 後")
    expect("[<mailto:a@example.org>](https://b.example)", "mailto:a@example.org", span)
    expect("[<mailto:a@example.org>](javascript:alert(1))", "mailto:a@example.org")
  }
}
