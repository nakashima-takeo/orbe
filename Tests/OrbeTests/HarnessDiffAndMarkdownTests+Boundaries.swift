import XCTest

@testable import Orbe

/// `HarnessDiffBuilder` の純削除＋行ズレ・末尾コンテキスト打ち切り・CRLF／混在改行・
/// 入力サイズ／行数安全上限・1 行スカラ上限・Bidi／制御文字可視化置換の境界を守る。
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
}
