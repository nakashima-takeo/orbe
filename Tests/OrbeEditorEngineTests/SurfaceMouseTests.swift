import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

@MainActor
final class SurfaceMouseTests: EngineTestCase {
  private let sample = "let value = 1\nfoo.bar baz\n  qux\n"

  func testClickCountsChooseTheUnit() throws {
    let opened = try open(sample)
    _ = host(opened)
    try click(opened, row: 1, column: 5)
    XCTAssertEqual(opened.surface.selectedRange, NSRange(location: 19, length: 0))
    try click(opened, row: 1, column: 5, clicks: 2)
    XCTAssertEqual(opened.surface.selectedRange, NSRange(location: 18, length: 3), "語")
    try click(opened, row: 1, column: 5, clicks: 3)
    XCTAssertEqual(opened.surface.selectedRange, NSRange(location: 14, length: 12), "行（改行まで）")
    try click(opened, row: 1, column: 5, clicks: 4)
    XCTAssertEqual(opened.surface.selectedRange, NSRange(location: 0, length: 32), "全体")
  }

  func testDragAndShiftClickKeepTheWordUnit() throws {
    let opened = try open(sample)
    _ = host(opened)
    try mouse(opened, .leftMouseDown, at: point(opened, row: 1, column: 9), clicks: 2)
    try mouse(opened, .leftMouseDragged, at: point(opened, row: 0, column: 5), clicks: 2)
    XCTAssertEqual(
      opened.surface.selectedRange, NSRange(location: 4, length: 25 - 4), "上へ伸ばすと語の始まりまで")
    XCTAssertEqual(opened.surface.caretLocation, 4)
    try mouse(opened, .leftMouseUp, at: point(opened, row: 0, column: 5), clicks: 2)
    try click(opened, row: 2, column: 3, flags: .shift)
    XCTAssertEqual(
      opened.surface.selectedRange, NSRange(location: 22, length: 31 - 22), "⇧クリックも語の単位で、元の語から")
  }

  func testClicksBelowTheLastLineAndAfterAFarJump() throws {
    let opened = try open(sample)
    _ = host(opened)
    try click(opened, row: 20, column: 2)
    XCTAssertEqual(opened.surface.caretLocation, 32)
    let long = try open((0..<5000).map { "row \($0)" }.joined(separator: "\n"))
    _ = host(long)
    long.surface.scroll(toFirstLine: 4000)
    try click(long, row: 0, column: 4)
    XCTAssertEqual(long.document.text.row(containing: long.surface.caretLocation), 4000)
    XCTAssertEqual(long.surface.caretLocation, long.document.text.lineStart(4000) + 4)
  }

  func testGutterSelectsLines() throws {
    let opened = try open(sample)
    _ = host(opened)
    let gutter = { (row: Int) in CGPoint(x: 8, y: self.point(opened, row: row, column: 0).y) }
    try mouse(opened, .leftMouseDown, at: gutter(1))
    try mouse(opened, .leftMouseDragged, at: gutter(2))
    try mouse(opened, .leftMouseUp, at: gutter(2))
    let lines = NSRange(location: 14, length: 32 - 14)
    XCTAssertEqual(opened.surface.selectedRange, lines)
    let marks = CGPoint(
      x: opened.surface.config.columnWidth(lineCount: 4) - 3, y: gutter(1).y)
    try mouse(opened, .leftMouseDown, at: marks)
    XCTAssertEqual(opened.surface.selectedRange, lines, "印の列は何もしない")
  }

  func testCommandClickOpensALinkOnRelease() throws {
    let opened = try open("see https://example.com/a and file:///tmp/a.txt#L10 now\n")
    _ = host(opened)
    let host = RecordingHost()
    var settledInsideOpenLink: [Bool] = []
    host.onOpenLink = { _ in
      var settled = false
      transactMetalTextSurfaces({}, then: { settled = true })
      settledInsideOpenLink.append(settled)
    }
    opened.surface.host = host
    let on = point(opened, row: 0, column: 10)
    try mouse(opened, .leftMouseDown, at: on, flags: .command)
    try mouse(opened, .leftMouseUp, at: on, flags: .command)
    XCTAssertEqual(host.links, ["https://example.com/a"])
    XCTAssertEqual(opened.surface.selectedRange, NSRange(location: 0, length: 0), "選択は動かない")

    let onFile = point(opened, row: 0, column: 35)
    try mouse(opened, .leftMouseDown, at: onFile, flags: .command)
    try mouse(opened, .leftMouseUp, at: onFile, flags: .command)
    XCTAssertEqual(host.links, ["https://example.com/a", "file:///tmp/a.txt#L10"])
    XCTAssertEqual(
      settledInsideOpenLink, [true, true],
      "openLink は surface.input の取引外で呼ばれるため、中でまとめた取引の確定後仕事が即座に走る")

    try mouse(opened, .leftMouseDown, at: on, flags: .command)
    try mouse(opened, .leftMouseDragged, at: point(opened, row: 0, column: 20), flags: .command)
    try mouse(opened, .leftMouseUp, at: point(opened, row: 0, column: 20), flags: .command)
    XCTAssertEqual(host.links.count, 2, "動かして離せば開かない")
    XCTAssertEqual(opened.surface.selectedRange.length, 0, "その間は選択が伸びない")

    let edge = point(opened, row: 0, column: 24.5)
    try mouse(opened, .leftMouseDown, at: edge, flags: .command)
    try mouse(opened, .leftMouseUp, at: CGPoint(x: edge.x + 2, y: edge.y), flags: .command)
    XCTAssertEqual(host.links.count, 2, "動きが 2pt でも URL の外で離せば開かない")

    try click(opened, row: 0, column: 10)
    XCTAssertEqual(host.links.count, 2, "素のクリックはキャレットを置くだけ")
    XCTAssertEqual(opened.surface.caretLocation, 10)
    try click(opened, row: 0, column: 1, flags: .command)
    XCTAssertEqual(host.links.count, 2, "URL の外の ⌘クリックは開かない")
    XCTAssertEqual(opened.surface.caretLocation, 1, "URL の外の ⌘クリックはキャレットを置く")
    try click(opened, row: 0, column: 10, flags: [.command, .shift])
    XCTAssertEqual(host.links.count, 2, "⌘⇧クリックは URL の上でも開かない")
    XCTAssertEqual(
      opened.surface.selectedRange, NSRange(location: 1, length: 9), "⌘⇧クリックは選択を伸ばす")
  }

  func testClicksLandOnRightToLeftCharacters() throws {
    let opened = try open("ab שלום cd\nمرحبا\nאבג 12\n")
    _ = host(opened)
    let config = opened.surface.config
    let column = config.columnWidth(lineCount: opened.document.text.lineCount)
    for (row, offset) in [(0, 4), (0, 6), (1, 2), (2, 1)] {
      let x = caretX(opened, row: row, offset: offset)
      let y = config.topInset + (CGFloat(row) + 0.5) * config.lineHeight
      try mouse(opened, .leftMouseDown, at: CGPoint(x: column + x - 1, y: y))
      try mouse(opened, .leftMouseUp, at: CGPoint(x: column + x - 1, y: y))
      XCTAssertEqual(
        opened.surface.caretLocation, opened.document.text.lineStart(row) + offset,
        "行 \(row) の位置 \(offset) の字の右の縁のすぐ左")
    }
  }

  func testFourClicksSelectAllAndDraggingKeepsIt() throws {
    let opened = try open(sample)
    _ = host(opened)
    try mouse(opened, .leftMouseDown, at: point(opened, row: 1, column: 5), clicks: 4)
    try mouse(opened, .leftMouseDragged, at: point(opened, row: 1, column: 7), clicks: 4)
    try mouse(opened, .leftMouseUp, at: point(opened, row: 1, column: 7), clicks: 4)
    XCTAssertEqual(opened.surface.selectedRange, NSRange(location: 0, length: 32))
  }

  func testFourClicksSelectAllWithoutScrolling() throws {
    let opened = try open((0..<3000).map { "row \($0)" }.joined(separator: "\n"))
    _ = host(opened, size: CGSize(width: 600, height: 400))
    try click(opened, row: 1, column: 2, clicks: 4)
    XCTAssertEqual(opened.surface.selectedRange.length, opened.document.text.length)
    XCTAssertEqual(opened.surface.placed.scroll.peek(at: 0).position.y, 0, "末尾へ飛ばない")
    XCTAssertEqual(opened.surface.viewportLines.first, 0)
  }

  func testControlClickArrivingAsMouseDownLeavesTheSelection() throws {
    let opened = try open(sample)
    _ = host(opened)
    opened.surface.selectedRange = NSRange(location: 2, length: 0)
    try click(opened, row: 1, column: 5, flags: .control)
    XCTAssertEqual(opened.surface.selectedRange, NSRange(location: 2, length: 0))
    let gutter = CGPoint(x: 8, y: point(opened, row: 1, column: 0).y)
    try mouse(opened, .leftMouseDown, at: gutter, flags: .control)
    try mouse(opened, .leftMouseUp, at: gutter, flags: .control)
    XCTAssertEqual(opened.surface.selectedRange, NSRange(location: 2, length: 0), "行番号の列")
  }

  func testGutterDragUpwardKeepsThePressedLine() throws {
    let opened = try open("a\nbb\nccc\ndddd")
    _ = host(opened)
    let text = opened.document.text
    let gutter = { (row: Int) in CGPoint(x: 8, y: self.point(opened, row: row, column: 0).y) }
    try mouse(opened, .leftMouseDown, at: gutter(2))
    try mouse(opened, .leftMouseDragged, at: gutter(0))
    XCTAssertEqual(opened.surface.selectedRange, NSRange(location: 0, length: text.lineStart(3)))
    XCTAssertEqual(opened.surface.caretLocation, 0, "動く側の端は先頭")
    try mouse(opened, .leftMouseDragged, at: gutter(2))
    try mouse(opened, .leftMouseUp, at: gutter(2))
    XCTAssertEqual(
      opened.surface.selectedRange,
      NSRange(location: text.lineStart(2), length: text.lineStart(3) - text.lineStart(2)))
    try mouse(opened, .leftMouseDown, at: gutter(3))
    try mouse(opened, .leftMouseUp, at: gutter(3))
    XCTAssertEqual(
      opened.surface.selectedRange,
      NSRange(location: text.lineStart(3), length: text.length - text.lineStart(3)), "最終行")
  }
}
