import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

extension SurfaceInputMethodTests {
  private func place(_ opened: Opened, _ cursors: [Cursor]) {
    opened.surface.inputScope {
      opened.surface.editor.select(
        CursorList(cursors[0], others: Array(cursors.dropFirst())), reveal: .none)
    }
  }

  func testCompositionReachesEveryCursor() throws {
    let opened = try open("ab\ncd\n")
    _ = host(opened)
    fakeInputMethod(opened)
    place(opened, [Cursor(1), Cursor(4)])
    replay([.mark("か"), .mark("かな")], on: opened)
    XCTAssertEqual(text(opened.document), "aかなb\ncかなd\n")
    XCTAssertEqual(
      opened.surface.drawn.caret.marked?.ranges,
      [NSRange(location: 1, length: 2), NSRange(location: 6, length: 2)], "未確定は全カーソルに出る")
    XCTAssertEqual(opened.surface.drawn.caret.carets, [3, 8], "キャレットは各カーソルの注目位置")
    replay([.insert("仮名")], on: opened)
    XCTAssertEqual(text(opened.document), "a仮名b\nc仮名d\n")
    XCTAssertEqual(
      opened.surface.cursorSelections, [3, 8].map { NSRange(location: $0, length: 0) })
    opened.surface.placed.view.undoManager?.undo()
    XCTAssertEqual(text(opened.document), "ab\ncd\n")
    XCTAssertEqual(
      opened.surface.cursorSelections, [1, 4].map { NSRange(location: $0, length: 0) },
      "カーソルの並びも戻る")
  }

  func testCompositionReplacesEverySelection() throws {
    let opened = try open("ab ab\n")
    _ = host(opened)
    fakeInputMethod(opened)
    let selections = [NSRange(location: 0, length: 2), NSRange(location: 3, length: 2)]
    place(opened, [.selecting(selections[0]), .selecting(selections[1], reversed: true)])
    replay([.mark("か")], on: opened)
    XCTAssertEqual(text(opened.document), "か か\n")
    XCTAssertEqual(
      opened.surface.drawn.caret.marked?.ranges,
      [NSRange(location: 0, length: 1), NSRange(location: 2, length: 1)])
    replay([.insert("火")], on: opened)
    XCTAssertEqual(text(opened.document), "火 火\n")
    opened.surface.placed.view.undoManager?.undo()
    XCTAssertEqual(text(opened.document), "ab ab\n")
    XCTAssertEqual(opened.surface.cursorSelections, selections)
  }

  func testRelativeReplacementsStayInsideEachCursorsLine() throws {
    let opened = try open("ab\ncd\n")
    _ = host(opened)
    fakeInputMethod(opened)
    place(opened, [Cursor(2), Cursor(3)])
    replay([.mark("x", replacement: NSRange(location: 1, length: 1))], on: opened)
    XCTAssertEqual(text(opened.document), "ax\nxcd\n", "行頭のカーソルは改行を消さずに入れる")
    XCTAssertEqual(
      opened.surface.drawn.caret.marked?.ranges,
      [NSRange(location: 1, length: 1), NSRange(location: 3, length: 1)])
    replay([.insert("y")], on: opened)
    XCTAssertEqual(text(opened.document), "ay\nycd\n")
    opened.surface.placed.view.undoManager?.undo()
    XCTAssertEqual(text(opened.document), "ab\ncd\n")
  }

  func testCancellingTheCompositionRestoresEveryCursor() throws {
    let opened = try open("ab ab\n")
    _ = host(opened)
    fakeInputMethod(opened)
    place(opened, [Cursor(1), Cursor(4)])
    replay([.mark("か")], on: opened)
    XCTAssertEqual(text(opened.document), "aかb aかb\n")
    opened.surface.placed.view.undo(nil)
    XCTAssertEqual(text(opened.document), "ab ab\n")
    XCTAssertEqual(
      opened.surface.cursorSelections, [1, 4].map { NSRange(location: $0, length: 0) })
  }

  func testAccentReplacementsReachEveryCursor() throws {
    let opened = try open("ex\ny\n")
    _ = host(opened)
    fakeInputMethod(opened)
    place(opened, [Cursor(2), Cursor(3)])
    replay([.insert("é", replacement: NSRange(location: 1, length: 1))], on: opened)
    XCTAssertEqual(text(opened.document), "eé\néy\n", "行頭のカーソルは前の行の改行を消さない")
    XCTAssertEqual(
      opened.surface.cursorSelections, [2, 4].map { NSRange(location: $0, length: 0) })
  }

  func testACursorLeftOutOfTheCompositionStaysOut() throws {
    let opened = try open("abcdef")
    _ = host(opened)
    fakeInputMethod(opened)
    place(opened, [Cursor(6), Cursor(5)])
    replay(
      [.mark("ABC", replacement: NSRange(location: 3, length: 3)), .insert("ABC")], on: opened)
    XCTAssertEqual(text(opened.document), "abcABC")

    let other = try open("abcdef")
    _ = host(other)
    fakeInputMethod(other)
    place(other, [Cursor(4), Cursor(5)])
    replay([.mark("x", replacement: NSRange(location: 2, length: 2)), .mark("xy")], on: other)
    XCTAssertEqual(text(other.document), "abxyef")
  }

  func testRelativeTargetsDoNotSplitGraphemes() throws {
    let opened = try open("a😀")
    _ = host(opened)
    fakeInputMethod(opened)
    place(opened, [Cursor(1), Cursor(3)])
    replay([.mark("X", replacement: NSRange(location: 0, length: 1)), .insert("X")], on: opened)
    XCTAssertEqual(text(opened.document), "XX")
  }

  func testCommittedCompositionCoalescesWithTypingAcrossCursors() throws {
    let opened = try open("ab\ncd\n")
    _ = host(opened)
    fakeInputMethod(opened)
    place(opened, [Cursor(1), Cursor(4)])
    type(opened, "x")
    replay([.mark("か"), .insert("か")], on: opened)
    XCTAssertEqual(text(opened.document), "axかb\ncxかd\n")
    opened.surface.placed.view.undoManager?.undo()
    XCTAssertEqual(text(opened.document), "ab\ncd\n")
  }

  func testRelativeTargetsStopAtTheEndOfTheLine() throws {
    let opened = try open("ab\ncd\n")
    _ = host(opened)
    fakeInputMethod(opened)
    place(opened, [Cursor(1), Cursor(2)])
    replay([.insert("X", replacement: NSRange(location: 1, length: 1))], on: opened)
    XCTAssertEqual(text(opened.document), "aXX\ncd\n")
  }

  func testThePrimaryMayComeAfterTheOtherCursors() throws {
    let opened = try open("ab\ncd\n")
    _ = host(opened)
    fakeInputMethod(opened)
    place(opened, [Cursor(4), Cursor(1)])
    replay([.mark("かな")], on: opened)
    XCTAssertEqual(text(opened.document), "aかなb\ncかなd\n")
    XCTAssertEqual(opened.surface.placed.view.markedRange(), NSRange(location: 6, length: 2))
    XCTAssertEqual(opened.surface.placed.view.selectedRange(), NSRange(location: 8, length: 0))
    XCTAssertEqual(opened.surface.drawn.caret.carets, [3, 8])
    replay([.insert("仮名")], on: opened)
    XCTAssertEqual(
      opened.surface.cursorSelections, [8, 3].map { NSRange(location: $0, length: 0) })
  }
}
