import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

extension SurfaceMouseTests {
  private var lines: String { "foo bar baz\nqux quux\nend\n" }

  private func cursors(_ opened: Opened) -> [NSRange] {
    opened.surface.cursorSelections
  }

  func testOptionClickAddsAndRemovesCursors() throws {
    let opened = try open(lines)
    _ = host(opened)
    try click(opened, row: 0, column: 1)
    try click(opened, row: 1, column: 2, flags: .option)
    XCTAssertEqual(
      cursors(opened), [NSRange(location: 1, length: 0), NSRange(location: 14, length: 0)])
    try click(opened, row: 2, column: 1, flags: .option)
    XCTAssertEqual(cursors(opened).count, 3)
    try click(opened, row: 1, column: 2, flags: .option)
    XCTAssertEqual(
      cursors(opened), [NSRange(location: 1, length: 0), NSRange(location: 22, length: 0)],
      "既存のカーソルの上なら外す")
    try click(opened, row: 0, column: 1, flags: .option)
    XCTAssertEqual(cursors(opened), [NSRange(location: 22, length: 0)])
    try click(opened, row: 2, column: 1, flags: .option)
    XCTAssertEqual(cursors(opened), [NSRange(location: 22, length: 0)], "1 本なら外さない（まとまる）")
  }

  func testOptionClickOnEitherEndOfASelectionRemovesThatCursor() throws {
    let opened = try open(lines)
    _ = host(opened)
    for column in [0, 3] {
      opened.surface.inputScope {
        opened.surface.editor.select(
          CursorList(.selecting(NSRange(location: 0, length: 3)), others: [Cursor(22)]),
          reveal: .none)
      }
      try click(opened, row: 0, column: CGFloat(column), flags: .option)
      XCTAssertEqual(cursors(opened), [NSRange(location: 22, length: 0)], "桁 \(column)")
    }
  }

  func testRemovingThePrimaryPromotesTheNextCursorInTheList() throws {
    let opened = try open(lines)
    _ = host(opened)
    try click(opened, row: 0, column: 1)
    try click(opened, row: 2, column: 1, flags: .option)
    try click(opened, row: 1, column: 2, flags: .option)
    try click(opened, row: 0, column: 1, flags: .option)
    XCTAssertEqual(
      cursors(opened), [NSRange(location: 22, length: 0), NSRange(location: 14, length: 0)])
  }

  func testOptionOnlyOnTheSecondClickActsLikeAPlainDoubleClick() throws {
    let opened = try open(lines)
    _ = host(opened)
    try click(opened, row: 1, column: 5)
    try click(opened, row: 1, column: 5, clicks: 2, flags: .option)
    XCTAssertEqual(cursors(opened), [NSRange(location: 16, length: 4)])

    try click(opened, row: 0, column: 1)
    try click(opened, row: 2, column: 1, flags: .option)
    try click(opened, row: 2, column: 1, flags: .option)
    try click(opened, row: 2, column: 1, clicks: 2, flags: .option)
    XCTAssertEqual(cursors(opened), [NSRange(location: 1, length: 0)])
  }

  func testAnEditDuringAnOptionDragEndsTheDrag() throws {
    let opened = try open(lines)
    _ = host(opened)
    try click(opened, row: 0, column: 1)
    try mouse(opened, .leftMouseDown, at: point(opened, row: 1, column: 2), flags: .option)
    opened.surface.editor.perform(.insert("Z"))
    let typed = cursors(opened)
    try mouse(opened, .leftMouseDragged, at: point(opened, row: 1, column: 6), flags: .option)
    try mouse(opened, .leftMouseUp, at: point(opened, row: 1, column: 6), flags: .option)
    XCTAssertEqual(cursors(opened), typed)
  }

  func testOptionDragExtendsOnlyTheAddedCursor() throws {
    let opened = try open(lines)
    _ = host(opened)
    try click(opened, row: 0, column: 1)
    try mouse(opened, .leftMouseDown, at: point(opened, row: 0, column: 6), flags: .option)
    try mouse(opened, .leftMouseDragged, at: point(opened, row: 0, column: 9), flags: .option)
    XCTAssertEqual(
      cursors(opened), [NSRange(location: 1, length: 0), NSRange(location: 6, length: 3)])
    try mouse(opened, .leftMouseDragged, at: point(opened, row: 0, column: 0), flags: .option)
    XCTAssertEqual(cursors(opened), [NSRange(location: 0, length: 6)], "重なればまとまる")
    try mouse(opened, .leftMouseDragged, at: point(opened, row: 0, column: 8), flags: .option)
    XCTAssertEqual(
      cursors(opened), [NSRange(location: 1, length: 0), NSRange(location: 6, length: 2)],
      "戻せば元に分かれる")
    try mouse(opened, .leftMouseUp, at: point(opened, row: 0, column: 8), flags: .option)
  }

  func testOptionMultiClicksTurnTheAddedCursorIntoAWordOrLine() throws {
    let opened = try open(lines)
    _ = host(opened)
    try click(opened, row: 0, column: 1)
    try click(opened, row: 1, column: 5, flags: .option)
    try click(opened, row: 1, column: 5, clicks: 2, flags: .option)
    XCTAssertEqual(
      cursors(opened), [NSRange(location: 1, length: 0), NSRange(location: 16, length: 4)])
    try click(opened, row: 1, column: 5, clicks: 3, flags: .option)
    XCTAssertEqual(
      cursors(opened), [NSRange(location: 1, length: 0), NSRange(location: 12, length: 9)])
  }

  func testRemovingFromTheGutterUsesTheMovingEndOfTheLine() throws {
    let opened = try open(lines)
    _ = host(opened)
    try click(opened, row: 0, column: 1)
    try click(opened, row: 2, column: 0, flags: .option)
    let gutter = CGPoint(x: 8, y: point(opened, row: 1, column: 0).y)
    try mouse(opened, .leftMouseDown, at: gutter, flags: .option)
    try mouse(opened, .leftMouseUp, at: gutter, flags: .option)
    XCTAssertEqual(cursors(opened), [NSRange(location: 1, length: 0)])
  }

  func testOptionClickOnTheGutterAddsLines() throws {
    let opened = try open(lines)
    _ = host(opened)
    try click(opened, row: 0, column: 1)
    let gutter = CGPoint(x: 8, y: point(opened, row: 1, column: 0).y)
    try mouse(opened, .leftMouseDown, at: gutter, flags: .option)
    try mouse(opened, .leftMouseUp, at: gutter, flags: .option)
    XCTAssertEqual(
      cursors(opened), [NSRange(location: 1, length: 0), NSRange(location: 12, length: 9)])
  }

  func testOptionPressOnASelectionAddsACursorAndShiftOptionExtends() throws {
    let opened = try open(lines)
    _ = host(opened)
    opened.surface.selectedRange = NSRange(location: 4, length: 3)
    try mouse(opened, .leftMouseDown, at: point(opened, row: 0, column: 5), flags: .option)
    try mouse(opened, .leftMouseDragged, at: point(opened, row: 0, column: 10), flags: .option)
    XCTAssertNil(opened.surface.placed.view.draggedText?.range, "本文のドラッグは始まらない")
    try mouse(opened, .leftMouseUp, at: point(opened, row: 0, column: 10), flags: .option)
    XCTAssertEqual(cursors(opened), [NSRange(location: 4, length: 6)], "足した 1 本が伸びて主にまとまる")
    XCTAssertEqual(text(opened.document), lines)
    try click(opened, row: 1, column: 1, flags: [.shift, .option])
    XCTAssertEqual(cursors(opened), [NSRange(location: 4, length: 9)], "⇧⌥ は主から 1 本に伸ばす")
  }
}
