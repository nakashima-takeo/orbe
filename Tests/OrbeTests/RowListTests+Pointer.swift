import AppKit
import XCTest

@testable import Orbe

extension RowListTests {
  private func hostUnderThePointer() -> (Hosted, OrbeWindowFake) {
    let source = Source()
    source.rowCount = 10
    let rows = RowList(source: source, rowHeight: rowHeight)
    let window = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.contentView = rows
    rows.update(rowsVersion: 0, selection: nil, emoji: nil, wantsFocus: false)
    rows.layoutSubtreeIfNeeded()
    holdUntilTestEnds(window)
    let hosted = Hosted(source: source, rows: rows, window: window)
    window.pointer = hosted.list.convert(NSPoint(x: 185, y: 50), to: nil)
    return (hosted, window)
  }

  private func move(_ hosted: Hosted, to point: NSPoint) {
    hosted.rows.mouseMoved(with: .mouse(.mouseMoved, at: point, in: hosted.window))
  }

  private func hovered(_ hosted: Hosted) -> [Int] {
    slots(hosted.list).filter { $0.pointer != nil }.compactMap(\.row)
  }

  func testTheHelpFollowsTheRowsUnderAStillPointer() {
    let (hosted, window) = hostUnderThePointer()
    move(hosted, to: window.pointer)
    XCTAssertEqual(hosted.list.toolTip, "row 2")
    hosted.source.label = "next"
    hosted.rows.update(rowsVersion: 1, selection: nil, emoji: nil, wantsFocus: false)
    XCTAssertEqual(hosted.list.toolTip, "next 2")
    XCTAssertEqual(hovered(hosted), [2])
  }

  func testOutsideTheListNoPathPutsTheHoverBack() {
    let (hosted, window) = hostUnderThePointer()
    move(hosted, to: window.pointer)
    move(hosted, to: NSPoint(x: 100, y: 300))
    XCTAssertEqual(hovered(hosted), [], "前提: 出た")

    hosted.rows.update(rowsVersion: 1, selection: nil, emoji: nil, wantsFocus: false)
    XCTAssertEqual(hovered(hosted), [], "読み直し")
    XCTAssertNil(hosted.list.toolTip)
    scroll(hosted, by: 20)
    XCTAssertEqual(hovered(hosted), [], "送り")

    hosted.source.anchor = RowListAnchor(pressed: 3, successor: 4)
    press(hosted, at: hosted.list.convert(window.pointer, from: nil))
    hosted.rows.update(rowsVersion: 2, selection: nil, emoji: nil, wantsFocus: false)
    XCTAssertEqual(hovered(hosted), [3], "押せば列の中")
  }
}
