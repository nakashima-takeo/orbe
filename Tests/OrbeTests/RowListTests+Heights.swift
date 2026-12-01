import AppKit
import XCTest

@testable import Orbe

/// 行ごとに高さの違う列——行は上から順に、源が答えたそれぞれの高さで並ぶ。押した位置から引く行と、行を描く位置は、
/// この並びに合う。
///
/// 壊れると何が起きるか。PR の変更ファイルの列（「概要」の行だけが高い）とコミットの列（行の高さが 2 通り）で、押した
/// 行と違う行のファイルが開く・チェックが別の行に付く。行が並びとずれた位置に描かれ、送った先の行が描かれずに空く。
/// コミットの列の末尾まで送れない。
extension RowListTests {
  /// 押した位置の行の番号を、行の境目の前後とも、高さの並びどおりに源へ渡す。行は並びの位置に、その高さで描く。下へ
  /// 送った先でも同じ。
  func testRowsOfDifferentHeightsAreHitAndDrawnWhereTheyStack() throws {
    let hosted = host()
    let list = hosted.list
    // 上端は 0・28・52・96、行 3 からは 44 ずつ（行 7 は 272〜316）。
    hosted.source.heights = [28, 24, 44] + Array(repeating: 44, count: 40)
    hosted.source.rowCount = 43
    hosted.rows.update(rowsVersion: 1, selection: nil, emoji: nil, wantsFocus: false)
    XCTAssertEqual(
      list.frame.height, 28 + 24 + 44 * 41 + rowHeight, "行の高さの和＋最後の行の下に 1 行分の空き")

    for y: CGFloat in [27, 29, 51, 53, 95, 97] {
      press(hosted, at: NSPoint(x: 13, y: y))
    }
    XCTAssertEqual(
      hosted.source.clicks, ["click 0", "click 1", "click 1", "click 2", "click 2", "click 3"])
    XCTAssertEqual(try XCTUnwrap(slot(list, 2)).frame, NSRect(x: 0, y: 52, width: 200, height: 44))

    scroll(hosted, by: 280)
    XCTAssertEqual(
      try XCTUnwrap(slot(list, 7), "送った先の上端の行を描く").frame,
      NSRect(x: 0, y: 272, width: 200, height: 44))
    press(hosted, at: NSPoint(x: 13, y: 300))
    XCTAssertEqual(hosted.source.clicks.last, "click 7")
  }

  /// 高い行の後に低い行が続く列で、見える高さが増えても、見えている行はどれも描く。
  func testEveryVisibleRowIsDrawnWhenTheViewGrowsOverShortRows() {
    let hosted = host()
    hosted.source.heights = [44] + Array(repeating: 24, count: 40)
    hosted.source.rowCount = 41
    hosted.rows.update(rowsVersion: 1, selection: nil, emoji: nil, wantsFocus: false)

    hosted.window.setContentSize(NSSize(width: 200, height: 300))
    hosted.rows.layoutSubtreeIfNeeded()
    // 見えている縦 0〜300 に掛かるのは、行 0〜11（行 11 の上端は 284）。
    for row in 0...11 {
      XCTAssertNotNil(slot(hosted.list, row), "行 \(row) を描く")
    }
  }
}
