import AppKit
import XCTest

@testable import Orbe

extension RowListTests {
  func testDoubleClickIsSuppressedWhenSecondClickLandsOnADifferentRow() {
    let hosted = host(rowCount: 4)
    func press(x: CGFloat, y: CGFloat, count: Int) {
      self.press(hosted, at: NSPoint(x: x, y: y), clickCount: count)
    }
    press(x: 13, y: 1.5 * rowHeight, count: 1)
    press(x: 13, y: 2.5 * rowHeight, count: 2)
    press(x: 13, y: 2.5 * rowHeight, count: 1)
    press(x: 13, y: 2.5 * rowHeight, count: 2)
    press(x: 190, y: 3.5 * rowHeight, count: 1)
    press(x: 13, y: 3.5 * rowHeight, count: 2)
    press(x: 13, y: 0.5 * rowHeight, count: 1)
    hosted.list.keyDown(with: key(.downArrow))
    press(x: 13, y: 0.5 * rowHeight, count: 2)
    press(x: 13, y: 0.5 * rowHeight, count: 1)
    press(x: 20, y: 4.5 * rowHeight, count: 1)
    press(x: 13, y: 0.5 * rowHeight, count: 2)
    press(x: 13, y: 3.5 * rowHeight, count: 1)
    press(x: 190, y: 3.5 * rowHeight, count: 2)
    press(x: 13, y: 3.5 * rowHeight, count: 3)
    press(x: 13, y: 1.5 * rowHeight, count: 1)
    hosted.list.pointerMoved(inside: false)
    press(x: 13, y: 1.5 * rowHeight, count: 2)
    press(x: 13, y: 2.5 * rowHeight, count: 1)
    hosted.window.contentView = nil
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
