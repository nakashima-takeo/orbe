import AppKit
import XCTest

@testable import Orbe

extension RowListTests {
  /// 1 クリック目と別の行に当たった 2 クリック目（折りたたみで別行が滑り込んだ場合など）や、部品・空き・キー後の
  /// 2 クリック目は `doubleClick` を呼ばない。
  func testDoubleClickIsSuppressedWhenSecondClickLandsOnADifferentRow() {
    let hosted = host(rowCount: 4)
    func press(x: CGFloat, y: CGFloat, count: Int) {
      self.press(hosted, at: NSPoint(x: x, y: y), clickCount: count)
    }
    press(x: 13, y: 1.5 * rowHeight, count: 1)
    press(x: 13, y: 2.5 * rowHeight, count: 2)  // 別行への 2 クリック目
    press(x: 13, y: 2.5 * rowHeight, count: 1)
    press(x: 13, y: 2.5 * rowHeight, count: 2)  // 同じ行への 2 クリック目
    press(x: 190, y: 3.5 * rowHeight, count: 1)  // 部品クリック
    press(x: 13, y: 3.5 * rowHeight, count: 2)  // 部品後の行地への 2 クリック目
    press(x: 13, y: 0.5 * rowHeight, count: 1)
    hosted.list.keyDown(with: key(.downArrow))
    press(x: 13, y: 0.5 * rowHeight, count: 2)  // キー後の 2 クリック目
    press(x: 13, y: 0.5 * rowHeight, count: 1)  // 行外クリック前に multiClickRow を立てる
    press(x: 20, y: 4.5 * rowHeight, count: 1)  // 行外クリック
    press(x: 13, y: 0.5 * rowHeight, count: 2)  // 行外後の 2 クリック目
    press(x: 13, y: 3.5 * rowHeight, count: 1)  // 地 → 部品 → 地の連打
    press(x: 190, y: 3.5 * rowHeight, count: 2)  // 同一行の部品クリックで multiClickRow を落とす
    press(x: 13, y: 3.5 * rowHeight, count: 3)  // その後の地クリックは doubleClick にならない
    press(x: 13, y: 1.5 * rowHeight, count: 1)
    hosted.list.pointerMoved(inside: false)  // ポインタが列から出た
    press(x: 13, y: 1.5 * rowHeight, count: 2)
    press(x: 13, y: 2.5 * rowHeight, count: 1)
    hosted.window.contentView = nil  // 窓から外れて載り直した
    hosted.window.contentView = hosted.rows
    hosted.rows.layoutSubtreeIfNeeded()
    press(x: 13, y: 2.5 * rowHeight, count: 2)
    XCTAssertEqual(
      hosted.source.clicks,
      [
        "click 1", "click 2", "double 2", "press 3 0", "click 0", "click 0", "click 3", "click 1",
        "click 2",
      ])
  }
}
