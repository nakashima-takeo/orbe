import AppKit
import PDFKit
import SwiftUI
import XCTest

@testable import Orbe

/// `HarnessDiffBuilder` の純削除＋行ズレ・末尾コンテキスト打ち切り・CRLF／混在改行・
/// NFC/NFD 差分検出・入力サイズ／行数安全上限・1 行スカラ上限・Bidi／制御文字可視化置換、
/// `.harnessStream` 脚注保護、および `HarnessDiffBlockView` の `allowsEditorInspect` / 500 スカラパスを守る。
extension HarnessDiffAndMarkdownTests {
  /// 純削除ハンクで行数ズレが生じた後のハンク間文脈・後続ハンク行番号と、
  /// 最終ハンク後の末尾コンテキスト打ち切り（`contextLines` 超過分を出さない）を守る。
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

  /// CRLF 新規ファイル・4 行目以降の CRLF 編集・CRLF/LF 混在ファイルで
  /// `0x0A` 分割と行末 `\r` 除去が行われ、空表示や行ズレを起こさない。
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

  /// 入力バイト／行数安全上限で `isInputTooLarge == true` を即返し、
  /// 表示行の 2,000 スカラ上限（末尾 `"…"`）と Bidi／制御／行内改行の `\u{XXXX}` 可視化を守る。
  func testDiffBuilderEnforcesInputCapsScalarLimitAndVisualEscaping() {
    // 1. バイト上限（単体・合算）超過は LineDiff 前に inputTooLarge を返す。
    let overBytes = String(repeating: "x", count: HarnessDiffBuilder.maxInputBytes + 1)
    XCTAssertEqual(HarnessDiffBuilder.build(oldText: nil, newText: overBytes), .inputTooLarge)
    let halfOver = String(repeating: "x", count: HarnessDiffBuilder.maxInputBytes / 2 + 1)
    XCTAssertEqual(
      HarnessDiffBuilder.build(oldText: halfOver, newText: halfOver + "y"), .inputTooLarge)

    // 2. 行数上限（20,000 行）超過は inputTooLarge、ちょうど上限は通常処理。
    let overLines = String(repeating: "a\n", count: HarnessDiffBuilder.maxInputLines + 1)
    XCTAssertEqual(HarnessDiffBuilder.build(oldText: nil, newText: overLines), .inputTooLarge)
    let exactLines = String(repeating: "a\n", count: HarnessDiffBuilder.maxInputLines)
    let atCap = HarnessDiffBuilder.build(oldText: nil, newText: exactLines)
    XCTAssertFalse(atCap.isInputTooLarge)
    XCTAssertEqual(atCap.addedCount, HarnessDiffBuilder.maxInputLines)
    XCTAssertEqual(atCap.rows.count, HarnessDiffBuilder.defaultMaxDisplayRows)

    // 3. 1 行 2,000 スカラ上限と末尾 "…"（エスケープ展開の途中切り防止含む）。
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

    // 4. Bidi・制御文字・行内改行・タグ文字は \u{XXXX} 可視化し、タブは保持する。
    let dirty = "a\u{202E}b\u{0007}c\rd\u{2028}e\u{2029}f\u{0085}g\u{E0001}h\ti\n"
    let expected =
      "a\\u{202E}b\\u{0007}c\\u{000D}d\\u{2028}e\\u{2029}f\\u{0085}g\\u{E0001}h\ti"
    XCTAssertEqual(
      HarnessDiffBuilder.build(oldText: nil, newText: dirty).rows,
      [.added(lineNumber: 1, text: expected)])
  }

  /// `.harnessStream` の脚注定義前処理保護は行頭・引用内・リスト内の空白なし脚注定義
  /// （日本語・URL・パス）を消失させず、フェンス（`` ` ``/`~`・引用内含む）および 4 スペース
  /// インデントコードブロック内の `[^1]:` にはバックスラッシュを混入させない。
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
    let outsideTexts = PrCommentMarkdown.blocks(outside, style: .harnessStream).map(\.text.string)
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
    let codeBlocks = PrCommentMarkdown.blocks(fencedAndIndented, style: .harnessStream)
    let codeTexts = codeBlocks.filter { $0.kind == .code }.map(\.text.string)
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
      codeBlocks.contains { $0.kind == .text && $0.text.string == "[^4]: 引用終了後の保護" },
      "引用脱出でフェンスが閉じた後の行頭脚注定義は保護されて残る")
  }

  /// NFC/NFD の正準等価文字列同士でも UTF-8 バイト列が異なれば `.empty` に潰さず差分検出する。
  func testDiffBuilderDetectsNfcNfdDifferences() {
    let nfc = "\u{304C}\n"  // が (NFC)
    let nfd = "\u{304B}\u{3099}\n"  // か + 濁点 (NFD)
    XCTAssertEqual(nfc, nfd, "前提: Swift の == は NFC と NFD を等価とみなす")
    XCTAssertEqual(HarnessDiffBuilder.build(oldText: nfc, newText: nfc), .empty)

    let diff = HarnessDiffBuilder.build(oldText: nfc, newText: nfd)
    XCTAssertNotEqual(diff, .empty, "NFC/NFD のみのバイト改変を無変更へ潰さない")
    XCTAssertEqual(diff.removedCount, 1)
    XCTAssertEqual(diff.addedCount, 1)
  }

  /// `HarnessDiffBlockView` は `allowsEditorInspect: false` で単数・複数・超過とも `⌘E` 案内を出さず、
  /// 201〜500 スカラの長いパスを 200 文字で切らず保持する。
  func testDiffBlockViewPreviewNoticeOmitsCommandEAndKeeps500ScalarPath() {
    let en = LocalizationStore(language: .en)
    let longPath = String(repeating: "a", count: 340) + "/tail-file.swift"
    let truncatedOne = HarnessDiffResult(
      rows: [.added(lineNumber: 1, text: "x")], addedCount: 2, removedCount: 0,
      truncatedRowCount: 1)
    let truncatedTwo = HarnessDiffResult(
      rows: [.added(lineNumber: 1, text: "x")], addedCount: 3, removedCount: 0,
      truncatedRowCount: 2)

    let previewOne = renderedDiffBlockStrings(
      path: longPath, result: truncatedOne, allowsEditorInspect: false, localization: en)
    XCTAssertTrue(previewOne.contains(longPath), "201〜500 スカラのパスを 200 スカラで切らない: \(previewOne)")
    XCTAssertTrue(previewOne.contains("1 more line omitted."), "got: \(previewOne)")
    XCTAssertFalse(previewOne.contains { $0.contains("⌘E") })

    let previewTwo = renderedDiffBlockStrings(
      path: "p.swift", result: truncatedTwo, allowsEditorInspect: false, localization: en)
    XCTAssertTrue(previewTwo.contains("2 more lines omitted."))
    XCTAssertFalse(previewTwo.contains { $0.contains("⌘E") })

    let previewLarge = renderedDiffBlockStrings(
      path: "p.swift", result: .inputTooLarge, allowsEditorInspect: false, localization: en)
    XCTAssertTrue(previewLarge.contains("Diff is too large to display inline."))
    XCTAssertFalse(previewLarge.contains { $0.contains("⌘E") })

    // 対照: allowsEditorInspect == true のストリームログ展開では ⌘E 案内を含む。
    let editorOne = renderedDiffBlockStrings(
      path: "p.swift", result: truncatedOne, allowsEditorInspect: true, localization: en)
    XCTAssertTrue(editorOne.contains("1 more line omitted. Press ⌘E to view the full diff."))
    let editorLarge = renderedDiffBlockStrings(
      path: "p.swift", result: .inputTooLarge, allowsEditorInspect: true, localization: en)
    let expectedLarge =
      "Diff is too large to display inline. Open in the editor (⌘E) to inspect."
    XCTAssertTrue(editorLarge.contains(expectedLarge))

    // 切り詰め後 empty (isTruncatedSource: true) は「差分はありません。」ではなく省略案内を出す。
    let truncatedEmpty = renderedDiffBlockStrings(
      path: "single.txt", result: .empty, allowsEditorInspect: false, isTruncatedSource: true,
      localization: en)
    XCTAssertTrue(truncatedEmpty.contains("Diff is too large to display inline."))
    XCTAssertFalse(truncatedEmpty.contains("No changes."))
    XCTAssertFalse(truncatedEmpty.contains { $0.contains("⌘E") })

    let plainEmpty = renderedDiffBlockStrings(
      path: "same.txt", result: .empty, allowsEditorInspect: false, isTruncatedSource: false,
      localization: en)
    XCTAssertTrue(plainEmpty.contains("No changes."))
    XCTAssertFalse(plainEmpty.contains("Diff is too large to display inline."))
  }

  private func renderedDiffBlockStrings(
    path: String,
    result: HarnessDiffResult,
    allowsEditorInspect: Bool,
    isTruncatedSource: Bool = false,
    localization: LocalizationStore
  ) -> [String] {
    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 640, height: 240),
      styleMask: [.borderless], backing: .buffered, defer: false)
    let hosting = NSHostingView(
      rootView: HarnessDiffBlockView(
        path: path,
        result: result,
        allowsEditorInspect: allowsEditorInspect,
        isTruncatedSource: isTruncatedSource
      )
      .frame(width: 640)
      .environment(\.localization, localization)
    )
    window.contentView = hosting
    defer { window.contentView = nil }
    hosting.layoutSubtreeIfNeeded()
    flush(window)
    return collectRenderedStrings(from: hosting)
  }

  private func collectRenderedStrings(from root: NSView) -> [String] {
    var collected: [String] = []
    var viewStack: [NSView] = [root]
    while let view = viewStack.popLast() {
      if let value = view.accessibilityValue() as? String, !value.isEmpty {
        collected.append(value)
      }
      viewStack.append(contentsOf: view.subviews)
    }
    if let rootLayer = root.layer {
      collected.append(contentsOf: extractLayerPDFStrings(from: rootLayer))
    }
    return collected
  }

  private func extractLayerPDFStrings(from rootLayer: CALayer) -> [String] {
    let data = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 2_000, height: 2_000)
    guard let consumer = CGDataConsumer(data: data as CFMutableData),
      let ctx = CGContext(consumer: consumer, mediaBox: &box, nil)
    else { return [] }
    var stack: [CALayer] = [rootLayer]
    while let layer = stack.popLast() {
      if layer.bounds.width > 0, layer.bounds.height > 0 {
        ctx.beginPDFPage(nil)
        ctx.saveGState()
        layer.draw(in: ctx)
        ctx.restoreGState()
        ctx.endPDFPage()
      }
      if let subs = layer.sublayers { stack.append(contentsOf: subs) }
    }
    ctx.closePDF()
    guard let doc = PDFDocument(data: data as Data) else { return [] }
    return (0..<doc.pageCount).compactMap {
      doc.page(at: $0)?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
    }.filter { !$0.isEmpty }
  }
}
