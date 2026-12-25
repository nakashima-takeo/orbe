import OrbeEditorCore
import XCTest

@testable import Orbe

@MainActor
final class HarnessDiffAndMarkdownTests: OrbeTestCase {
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

    let deletedAll = HarnessDiffBuilder.build(oldText: "a\nb\n", newText: "", contextLines: 2)
    XCTAssertEqual(deletedAll.removedCount, 2)
    XCTAssertEqual(deletedAll.addedCount, 0)
    XCTAssertEqual(
      deletedAll.rows,
      [.removed(lineNumber: 1, text: "a"), .removed(lineNumber: 2, text: "b")],
      "全削除で末尾番兵の空コンテキスト行を露出しない")

    let appendedEmpty = HarnessDiffBuilder.build(oldText: "", newText: "a\nb\n", contextLines: 2)
    XCTAssertEqual(appendedEmpty.removedCount, 0)
    XCTAssertEqual(appendedEmpty.addedCount, 2)
    XCTAssertEqual(
      appendedEmpty.rows,
      [.added(lineNumber: 1, text: "a"), .added(lineNumber: 2, text: "b")],
      "空ファイルへの追記で末尾番兵の空コンテキスト行を露出しない")
  }

  func testDiffBuilderInsertsContextAndHunkSeparatorAtExactGapBoundary() {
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

  func testDiffBuilderTruncatesAtMaxDisplayRowsAndHandlesEditLimitSafely() {
    let newLines = (1...450).map { "line-\($0)" }.joined(separator: "\n") + "\n"
    let truncated = HarnessDiffBuilder.build(oldText: nil, newText: newLines)
    XCTAssertEqual(truncated.rows.count, HarnessDiffBuilder.defaultMaxDisplayRows)
    XCTAssertEqual(truncated.addedCount, 450, "切り詰めても全体の追加行集計を保つ")
    XCTAssertEqual(truncated.removedCount, 0)
    XCTAssertEqual(truncated.truncatedRowCount, 50)

    var oldTwoHunks = (1...1_200).map { "common-\($0)" }
    var newTwoHunks = oldTwoHunks
    oldTwoHunks[0] = "old-head"
    newTwoHunks[0] = "new-head"
    oldTwoHunks[1_199] = "old-tail"
    newTwoHunks[1_199] = "new-tail"
    let twoHunks = HarnessDiffBuilder.build(
      oldText: oldTwoHunks.joined(separator: "\n") + "\n",
      newText: newTwoHunks.joined(separator: "\n") + "\n",
      contextLines: 2)
    XCTAssertEqual(twoHunks.removedCount, 2, "1,000 行超でも編集距離 <= 2,000 は 2 ハンクを維持する")
    XCTAssertEqual(twoHunks.addedCount, 2)
    XCTAssertTrue(
      twoHunks.rows.contains(.hunkSeparator(skippedLines: 1_194)),
      "2 ハンク間の未変更行がセパレータで省略される")

    let midCommon = (1...10).map { "mid-\($0)" }
    let oldOver = (1...550).map { "a-old-\($0)" } + midCommon + (1...550).map { "b-old-\($0)" }
    let newOver = (1...550).map { "a-new-\($0)" } + midCommon + (1...550).map { "b-new-\($0)" }
    let overLimit = HarnessDiffBuilder.build(
      oldText: oldOver.joined(separator: "\n") + "\n",
      newText: newOver.joined(separator: "\n") + "\n")
    XCTAssertEqual(overLimit.removedCount, 1_110, "editLimit 超過時は中間共通行も含め単一ハンク化する")
    XCTAssertEqual(overLimit.addedCount, 1_110)
    XCTAssertEqual(overLimit.rows.count, HarnessDiffBuilder.defaultMaxDisplayRows)
    XCTAssertEqual(overLimit.truncatedRowCount, 2_220 - HarnessDiffBuilder.defaultMaxDisplayRows)
    XCTAssertFalse(
      overLimit.rows.contains {
        if case .hunkSeparator = $0 { return true }
        if case .context = $0 { return true }
        return false
      })
  }
}
