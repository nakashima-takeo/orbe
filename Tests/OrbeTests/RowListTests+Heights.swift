import AppKit
import XCTest

@testable import Orbe

extension RowListTests {
  func testRowsOfDifferentHeightsAreHitAndDrawnWhereTheyStack() throws {
    let hosted = host()
    let list = hosted.list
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

  func testEveryVisibleRowIsDrawnWhenTheViewGrowsOverShortRows() {
    let hosted = host()
    hosted.source.heights = [44] + Array(repeating: 24, count: 40)
    hosted.source.rowCount = 41
    hosted.rows.update(rowsVersion: 1, selection: nil, emoji: nil, wantsFocus: false)

    hosted.window.setContentSize(NSSize(width: 200, height: 300))
    hosted.rows.layoutSubtreeIfNeeded()
    for row in 0...11 {
      XCTAssertNotNil(slot(hosted.list, row), "行 \(row) を描く")
    }
  }
}
