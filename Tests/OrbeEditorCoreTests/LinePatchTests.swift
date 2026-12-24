import XCTest

@testable import OrbeEditorCore

/// 行単位パッチ合成（`LinePatch`）——全 4 象限・ハンク/行単位・未変更行除外・空ファイル・末尾改行・CRLF・
/// バイト厳密比較。壊れると画面で見ているハンクや行選択と別の内容がステージ・解除・破棄される。
final class LinePatchTests: XCTestCase {
  // MARK: - 象限 1〜3（不在を含む）

  func testBothAbsentIsNoOp() {
    let result = LinePatch.apply(
      old: .absent, new: .absent, selection: .init(oldLines: [0], newLines: [0]),
      direction: .forward)
    XCTAssertEqual(result, .init(content: .absent, changed: false))
  }

  func testAbsentToPresentStagesAndReversesByPhysicalLines() {
    let newText = "a\r\nb\r\nc\r\n"
    // 未追跡 CRLF の 1 行目だけステージしても裸 `\r` が生まれない。
    XCTAssertEqual(
      LinePatch.apply(
        old: .absent, new: .present(newText), selection: .init(newLines: [0]), direction: .forward),
      .init(content: .present("a\r\n"), changed: true))
    XCTAssertEqual(
      LinePatch.apply(
        old: .absent, new: .present(newText), selection: .init(newLines: [0, 2]),
        direction: .forward),
      .init(content: .present("a\r\nc\r\n"), changed: true))
    // 末尾センチネル（index 3）や範囲外は除外される。
    XCTAssertEqual(
      LinePatch.apply(
        old: .absent, new: .present(newText), selection: .init(newLines: [3, 99, -1]),
        direction: .forward),
      .init(content: .absent, changed: false))
    // 一部解除・破棄は残りの行を保つ。
    XCTAssertEqual(
      LinePatch.apply(
        old: .absent, new: .present(newText), selection: .init(newLines: [1]), direction: .reverse),
      .init(content: .present("a\r\nc\r\n"), changed: true))
    // 全実体行（末尾センチネルなし）の解除・破棄は空ファイルを残さず `.absent` へ遷移する。
    XCTAssertEqual(
      LinePatch.apply(
        old: .absent, new: .present(newText), selection: .init(newLines: [0, 1, 2]),
        direction: .reverse),
      .init(content: .absent, changed: true))
  }

  func testAbsentToPresentWithEmptyFile() {
    XCTAssertEqual(
      LinePatch.apply(
        old: .absent, new: .present(""), selection: .init(newLines: [0]), direction: .forward),
      .init(content: .present(""), changed: true))
    XCTAssertEqual(
      LinePatch.apply(
        old: .absent, new: .present(""), selection: .init(newLines: []), direction: .forward),
      .init(content: .absent, changed: false))
    XCTAssertEqual(
      LinePatch.apply(
        old: .absent, new: .present(""), selection: .init(newLines: [0]), direction: .reverse),
      .init(content: .absent, changed: true))
    XCTAssertEqual(
      LinePatch.apply(
        old: .absent, new: .present(""), selection: .init(newLines: [1]), direction: .reverse),
      .init(content: .present(""), changed: false))
  }

  func testPresentToAbsentIsDualOfAbsentToPresent() {
    let oldText = "one\ntwo\nthree"
    // 削除の 1 行目だけをステージすると残りの 2 行が残る。
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(oldText), new: .absent, selection: .init(oldLines: [0]), direction: .forward),
      .init(content: .present("two\nthree"), changed: true))
    // 全行の削除をステージすると `.absent`（index から削除）。
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(oldText), new: .absent, selection: .init(oldLines: [0, 1, 2]),
        direction: .forward),
      .init(content: .absent, changed: true))
    // 削除の 1 行目・3 行目だけを破棄（復元）する。
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(oldText), new: .absent, selection: .init(oldLines: [0, 2]),
        direction: .reverse),
      .init(content: .present("one\nthree"), changed: true))
    // 空ファイル削除のステージと復元。
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(""), new: .absent, selection: .init(oldLines: [0]), direction: .forward),
      .init(content: .absent, changed: true))
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(""), new: .absent, selection: .init(oldLines: [0]), direction: .reverse),
      .init(content: .present(""), changed: true))
  }

  // MARK: - 象限 4a（空ファイルとの差分）

  func testDiffAgainstEmptyCoversLeadingTrailingAndUnsharedCases() {
    // 末尾 `\n` 共有: `""` → `"a\nb\n"`（row 0 = "a", row 1 = "b", row 2 = ""）
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(""), new: .present("a\nb\n"), selection: .init(newLines: [0]),
        direction: .forward),
      .init(content: .present("a\n"), changed: true))
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(""), new: .present("a\nb\n"), selection: .init(newLines: [0, 1]),
        direction: .reverse),
      .init(content: .present(""), changed: true))
    // 先頭 `\n` 共有: `""` → `"\na\nb"`（row 0 = "", row 1 = "a", row 2 = "b"）
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(""), new: .present("\na\nb"), selection: .init(newLines: [1]),
        direction: .forward),
      .init(content: .present("\na"), changed: true))
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(""), new: .present("\na\nb"), selection: .init(newLines: [1, 2]),
        direction: .reverse),
      .init(content: .present(""), changed: true))
    // 共有なし: `""` → `"a\nb"`（空ファイル側のダミー行を混ぜない）
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(""), new: .present("a\nb"), selection: .init(oldLines: [0], newLines: [0]),
        direction: .forward),
      .init(content: .present("a"), changed: true))
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(""), new: .present("a\nb"), selection: .init(oldLines: [0]),
        direction: .forward),
      .init(content: .present(""), changed: false))
    // 共有なし CRLF: `""` → `"a\r\nb"` で 0 行目だけ選んでも裸 CR にしない
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(""), new: .present("a\r\nb"), selection: .init(newLines: [0]),
        direction: .forward),
      .init(content: .present("a\r\n"), changed: true))
    // 先頭 `\n` 共有の CRLF: `""` → `"\na\r\nb\r\n"` で 1 行目だけ選んでも裸 CR にしない
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(""), new: .present("\na\r\nb\r\n"), selection: .init(newLines: [1]),
        direction: .forward),
      .init(content: .present("\na\r\n"), changed: true))
    // 双対（非空 → 空）
    XCTAssertEqual(
      LinePatch.apply(
        old: .present("a\nb\n"), new: .present(""), selection: .init(oldLines: [0]),
        direction: .forward),
      .init(content: .present("b\n"), changed: true))
    XCTAssertEqual(
      LinePatch.apply(
        old: .present("a\nb\n"), new: .present(""), selection: .init(oldLines: [0]),
        direction: .reverse),
      .init(content: .present("a\n"), changed: true))
  }

  // MARK: - 象限 4b（両側非空: ハンク・行・未変更行・末尾改行・CRLF・バイト厳密比較）

  func testHunkAndLineSelectionAndUnchangedLinesExclusion() {
    let old = "1\n2\n3\n4\n5\n"
    let new = "1\nTWO\nTHREE\n4\nFIVE\n"
    let hunks = LineDiff.hunks(old: old, new: new, limit: LineDiff.diff)
    XCTAssertEqual(hunks.count, 2)

    // 1 つ目のハンクだけステージ
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(old), new: .present(new), selection: .hunk(hunks[0]), direction: .forward),
      .init(content: .present("1\nTWO\nTHREE\n4\n5\n"), changed: true))
    // 2 つ目のハンクだけ解除・破棄
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(old), new: .present(new), selection: .hunk(hunks[1]), direction: .reverse),
      .init(content: .present("1\nTWO\nTHREE\n4\n5\n"), changed: true))
    // 1 つ目のハンクの 1 行削除＋1 行追加だけ選び、未変更行（row 0, row 3）が混じっていても除外される。
    // 1 ハンク内では残る old 行（"3"）の後に追加する new 行（"TWO"）が並ぶ。
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(old), new: .present(new),
        selection: .init(oldLines: [0, 1, 3], newLines: [0, 1, 3]), direction: .forward),
      .init(content: .present("1\n3\nTWO\n4\n5\n"), changed: true))
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(old), new: .present(new),
        selection: .init(oldLines: [0, 1, 3], newLines: [0, 1, 3]), direction: .reverse),
      .init(content: .present("1\n2\nTHREE\n4\nFIVE\n"), changed: true))
    // 未変更行だけ選んでも変化なし
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(old), new: .present(new),
        selection: .init(oldLines: [0, 3], newLines: [0, 3]), direction: .forward),
      .init(content: .present(old), changed: false))
  }

  /// 連続する行を書き換えた区間から途中の 1 行だけを選ぶと、対になる行は元の位置で入れ替わる。対にならない行は、残した古い行の
  /// 後ろに並ぶ。
  func testALineInTheMiddleOfAHunkKeepsItsPlaceWhenItIsPaired() {
    let old = "let a = 1\nlet b = 1\nlet c = 1\n"
    let new = "let a = 2\nlet b = 2\nlet c = 2\n"
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(old), new: .present(new), selection: .init(oldLines: [1], newLines: [1]),
        direction: .forward),
      .init(content: .present("let a = 1\nlet b = 2\nlet c = 1\n"), changed: true))
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(old), new: .present(new), selection: .init(oldLines: [1], newLines: [1]),
        direction: .reverse),
      .init(content: .present("let a = 2\nlet b = 1\nlet c = 2\n"), changed: true))
    // 対の片側だけを選べば、両方の行がその位置に並ぶ。
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(old), new: .present(new), selection: .init(newLines: [1]),
        direction: .forward),
      .init(content: .present("let a = 1\nlet b = 1\nlet b = 2\nlet c = 1\n"), changed: true))
    // 対の後ろに足した行と、末尾改行の削除は、対の行と別に選べる。
    XCTAssertEqual(
      LinePatch.apply(
        old: .present("x\nlet a = 1\n"), new: .present("x\nlet a = 2\nadded"),
        selection: .init(oldLines: [1], newLines: [1]), direction: .forward),
      .init(content: .present("x\nlet a = 2\n"), changed: true))
    XCTAssertEqual(
      LinePatch.apply(
        old: .present("a\nb\nc\n"), new: .present("A\nB\nC\n"),
        selection: .init(oldLines: [1], newLines: [1]), direction: .forward),
      .init(content: .present("a\nc\nB\n"), changed: true))
  }

  func testTrailingNewlineSentinelPreservesPosition() {
    // `old = "a\nb\n"`, `new = "a\nB"` の行変更だけステージしても `"a\n\nB"` に壊れない。
    let old = "a\nb\n"
    let new = "a\nB"
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(old), new: .present(new), selection: .init(oldLines: [1], newLines: [1]),
        direction: .forward),
      .init(content: .present("a\nB\n"), changed: true))
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(old), new: .present(new), selection: .init(oldLines: [1], newLines: [1]),
        direction: .reverse),
      .init(content: .present("a\nb"), changed: true))
    // 末尾改行の削除だけを取り消す。
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(old), new: .present(new), selection: .init(oldLines: [2]),
        direction: .reverse),
      .init(content: .present("a\nB\n"), changed: true))
    // 逆向き: `old = "a\nb"`, `new = "a\nB\n"` の行変更だけステージしても末尾改行が混ざらない。
    XCTAssertEqual(
      LinePatch.apply(
        old: .present("a\nb"), new: .present("a\nB\n"),
        selection: .init(oldLines: [1], newLines: [1]), direction: .forward),
      .init(content: .present("a\nB"), changed: true))
    // 末尾改行の追加だけをステージする。
    XCTAssertEqual(
      LinePatch.apply(
        old: .present("a\nb"), new: .present("a\nB\n"), selection: .init(newLines: [2]),
        direction: .forward),
      .init(content: .present("a\nb\n"), changed: true))
  }

  func testBareCarriageReturnPrevention() {
    // `old = "a\r\nb"`, `new = "a\r\nc"` で `b` の削除だけステージしても文脈行 `"a\r"` が裸 CR に壊れない。
    XCTAssertEqual(
      LinePatch.apply(
        old: .present("a\r\nb"), new: .present("a\r\nc"), selection: .init(oldLines: [1]),
        direction: .forward),
      .init(content: .present("a\r\n"), changed: true))
    // 元から裸 `\r` で終わる本文では勝手に `\n` を足さない。
    XCTAssertEqual(
      LinePatch.apply(
        old: .present("a\r\nb\r"), new: .present("a\r\nc\r"),
        selection: .init(oldLines: [1], newLines: [1]), direction: .forward),
      .init(content: .present("a\r\nc\r"), changed: true))
    // CRLF 末尾の `\n` 削除（最終トークンが元改行ありかつ `\r` 終端）でも `allowBareCR` で `\n` を足し戻さない。
    XCTAssertEqual(
      LinePatch.apply(
        old: .present("a\r\n"), new: .present("a\r"), selection: .init(oldLines: [1]),
        direction: .forward),
      .init(content: .present("a\r"), changed: true))
  }

  func testByteExactComparisonDistinguishesNFCAndNFD() {
    let nfc = "caf\u{E9}\n"
    let nfd = "cafe\u{301}\n"
    XCTAssertEqual(nfc, nfd, "前提: String.== では等しい")
    let hunks = LineDiff.hunks(old: nfc, new: nfd, limit: LineDiff.diff)
    XCTAssertEqual(hunks.count, 1)

    let applied = LinePatch.apply(
      old: .present(nfc), new: .present(nfd), selection: .hunk(hunks[0]), direction: .forward)
    XCTAssertTrue(applied.changed)
    if case .present(let text) = applied.content {
      XCTAssertTrue(text.utf8.elementsEqual(nfd.utf8))
    } else {
      XCTFail("present を期待")
    }

    let untouched = LinePatch.apply(
      old: .present(nfc), new: .present(nfd), selection: .init(), direction: .forward)
    XCTAssertFalse(untouched.changed)
    if case .present(let text) = untouched.content {
      XCTAssertTrue(text.utf8.elementsEqual(nfc.utf8))
    } else {
      XCTFail("present を期待")
    }
  }

  func testPartialSliceOfPureInsertionHunk() {
    let old = "a\nd\n"
    let new = "a\nb1\nb2\nb3\nd\n"
    // 純粋追加ハンク（newLines: 1..<4）から中央の 1 行だけを選ぶ。
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(old), new: .present(new), selection: .init(newLines: [2]),
        direction: .forward),
      .init(content: .present("a\nb2\nd\n"), changed: true))
    XCTAssertEqual(
      LinePatch.apply(
        old: .present(old), new: .present(new), selection: .init(newLines: [2]),
        direction: .reverse),
      .init(content: .present("a\nb1\nb3\nd\n"), changed: true))
  }
}
