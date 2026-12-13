import AppKit
import OrbeEditorCore
import SwiftUI
import XCTest

@testable import Orbe

/// 共有 `PrCommentMarkdown` / `PrMarkdownView` の 2 層スタイル（`.prComment` 非退行と `.harnessStream` の
/// `parseSuggestions: false`・`parseFootnotes: false`・`inlineCodes` 記録）および `HarnessDiffBuilder` の全境界を守る。
///
/// 壊れると何が起きるか。ハーネスの Assistant 本文中の `suggestion` コードブロックが PR 提案 UI へ化ける、
/// インラインコードの背景判定が外れて無地になる。ツール展開の行差分で新規ファイルや無変更・ハンク境界・
/// 末尾改行番兵が崩れ、巨大 diff や編集上限超過時にアプリがフリーズまたは省略件数を誤表示する。
@MainActor
final class HarnessDiffAndMarkdownTests: OrbeTestCase {
  /// `.harnessStream` は `suggestion` を通常コードブロックとして扱い、`inlineCodes` 記録と
  /// ハーネス専用スタイルを適用しつつ、既定 `.prComment` の挙動を壊さない。
  func testHarnessStreamMarkdownDisablesSuggestionsAndRecordsInlineCodes() throws {
    let source = """
      **確認** と `code` と
      - 項目

      > ```suggestion
      > let next = 2
      > ```

      ```suggestion
      ```
      """

    let prBlocks = PrCommentMarkdown.blocks(source)
    XCTAssertEqual(
      prBlocks.map(\.kind),
      [.text, .text, .suggestion(deletes: false), .suggestion(deletes: true)],
      "既定 .prComment は suggestion ブロックを維持する")

    let harnessBlocks = PrCommentMarkdown.blocks(source, style: .harnessStream)
    XCTAssertEqual(
      harnessBlocks.map(\.kind), [.text, .text, .code, .code],
      ".harnessStream では parseSuggestions == false で suggestion が通常コードブロックになる")
    XCTAssertEqual(harnessBlocks[2].text.string, "let next = 2")
    XCTAssertEqual(harnessBlocks[2].quoteBars.count, 1, "引用内のコードブロックは引用線を保つ")
    XCTAssertEqual(harnessBlocks[1].indent, Theme.Layout.harnessMarkdownListIndent)

    let firstParagraph = try XCTUnwrap(harnessBlocks.first)
    XCTAssertEqual(
      firstParagraph.text.styles.first?.font, Theme.Typography.harnessAssistantBodyStrong as CTFont)
    let inlineCodeIndex = try XCTUnwrap(
      firstParagraph.text.styles.firstIndex {
        $0.font == (Theme.Typography.harnessAssistantCode as CTFont)
      }
    )
    XCTAssertTrue(
      firstParagraph.inlineCodes.contains(inlineCodeIndex),
      "PrMarkdownView のインラインコード背景判定用に inlineCodes へスタイル番号を記録する")
    XCTAssertEqual(firstParagraph.text.styles[inlineCodeIndex].leadingPadding, 0)

    // 描画層 2 プリセットが NSHostingView 上で有限サイズへレイアウトできる。
    let harnessHost = NSHostingView(
      rootView: PrMarkdownView(blocks: harnessBlocks, style: .harnessStream).frame(width: 480))
    let prHost = NSHostingView(rootView: PrMarkdownView(blocks: prBlocks).frame(width: 480))
    XCTAssertGreaterThan(harnessHost.fittingSize.height, 0)
    XCTAssertGreaterThan(prHost.fittingSize.height, 0)
  }

  /// 新規ファイル（`oldText == nil`）・無変更（`oldText == newText`）・末尾改行番兵の非露出を守る。
  func testDiffBuilderHandlesNewFileUnchangedAndTrailingNewlineSentinel() {
    XCTAssertEqual(HarnessDiffBuilder.build(oldText: nil, newText: ""), .empty)
    XCTAssertEqual(HarnessDiffBuilder.build(oldText: "same\n", newText: "same\n"), .empty)

    let newFile = HarnessDiffBuilder.build(oldText: nil, newText: "first\nsecond\n")
    XCTAssertEqual(newFile.addedCount, 2)
    XCTAssertEqual(newFile.removedCount, 0)
    XCTAssertEqual(newFile.truncatedRowCount, 0)
    XCTAssertEqual(
      newFile.rows,
      [.added(lineNumber: 1, text: "first"), .added(lineNumber: 2, text: "second")],
      "新規ファイルの末尾改行で余計な空追加行を増やさない")

    let appendedAtTail = HarnessDiffBuilder.build(
      oldText: "l1\nl2\nl3\n", newText: "l1\nl2\nl3\nl4\n", contextLines: 2)
    XCTAssertEqual(appendedAtTail.addedCount, 1)
    XCTAssertEqual(appendedAtTail.removedCount, 0)
    XCTAssertEqual(
      appendedAtTail.rows,
      [
        .context(lineNumber: 2, text: "l2"),
        .context(lineNumber: 3, text: "l3"),
        .added(lineNumber: 4, text: "l4"),
      ],
      "末尾改行ありの変更で末尾の番兵空行をコンテキスト行として露出しない")
  }

  /// ハンク間の未変更行数が `contextLines * 2` 以下なら連続コンテキスト、超えた場合のみ省略セパレータを挟む。
  func testDiffBuilderInsertsContextAndHunkSeparatorAtExactGapBoundary() {
    // gap == 4 (== contextLines * 2): セパレータなし。
    let oldGap4 = ["A", "c1", "c2", "c3", "c4", "B"].joined(separator: "\n") + "\n"
    let newGap4 = ["A2", "c1", "c2", "c3", "c4", "B2"].joined(separator: "\n") + "\n"
    let joined = HarnessDiffBuilder.build(oldText: oldGap4, newText: newGap4, contextLines: 2)
    XCTAssertFalse(
      joined.rows.contains {
        if case .hunkSeparator = $0 { return true }
        return false
      },
      "間隔が contextLines * 2 以下ならセパレータを挟まない")
    XCTAssertEqual(
      joined.rows,
      [
        .removed(lineNumber: 1, text: "A"),
        .added(lineNumber: 1, text: "A2"),
        .context(lineNumber: 2, text: "c1"),
        .context(lineNumber: 3, text: "c2"),
        .context(lineNumber: 4, text: "c3"),
        .context(lineNumber: 5, text: "c4"),
        .removed(lineNumber: 6, text: "B"),
        .added(lineNumber: 6, text: "B2"),
      ])

    // gap == 5 (== contextLines * 2 + 1): 前後 2 行 + skippedLines: 1 のセパレータ。
    let oldGap5 = ["A", "c1", "c2", "mid", "c3", "c4", "B"].joined(separator: "\n") + "\n"
    let newGap5 = ["A2", "c1", "c2", "mid", "c3", "c4", "B2"].joined(separator: "\n") + "\n"
    let separated = HarnessDiffBuilder.build(oldText: oldGap5, newText: newGap5, contextLines: 2)
    XCTAssertEqual(
      separated.rows,
      [
        .removed(lineNumber: 1, text: "A"),
        .added(lineNumber: 1, text: "A2"),
        .context(lineNumber: 2, text: "c1"),
        .context(lineNumber: 3, text: "c2"),
        .hunkSeparator(skippedLines: 1),
        .context(lineNumber: 5, text: "c3"),
        .context(lineNumber: 6, text: "c4"),
        .removed(lineNumber: 7, text: "B"),
        .added(lineNumber: 7, text: "B2"),
      ])
  }

  /// 400 行表示上限超過時は全体集計を保ったまま切り詰め件数を返し、`LineDiff` 編集上限超過でも安全に完了する。
  func testDiffBuilderTruncatesAtMaxDisplayRowsAndHandlesEditLimitSafely() {
    let newLines = (1...450).map { "line-\($0)" }.joined(separator: "\n") + "\n"
    let truncated = HarnessDiffBuilder.build(oldText: nil, newText: newLines)
    XCTAssertEqual(truncated.rows.count, HarnessDiffBuilder.defaultMaxDisplayRows)
    XCTAssertEqual(truncated.addedCount, 450, "切り詰めても全体の追加行集計を保つ")
    XCTAssertEqual(truncated.removedCount, 0)
    XCTAssertEqual(truncated.truncatedRowCount, 50)

    // 1,100 行全置換（編集距離 2,200 > editLimit 2,000）でも単一ハンク＋上限切り詰めで安全に返る。
    let oldHuge = (1...1_100).map { "old-\($0)" }.joined(separator: "\n") + "\n"
    let newHuge = (1...1_100).map { "new-\($0)" }.joined(separator: "\n") + "\n"
    let overLimit = HarnessDiffBuilder.build(oldText: oldHuge, newText: newHuge)
    XCTAssertEqual(overLimit.addedCount, 1_100)
    XCTAssertEqual(overLimit.removedCount, 1_100)
    XCTAssertEqual(overLimit.rows.count, HarnessDiffBuilder.defaultMaxDisplayRows)
    XCTAssertEqual(overLimit.truncatedRowCount, 2_200 - HarnessDiffBuilder.defaultMaxDisplayRows)
  }
}
