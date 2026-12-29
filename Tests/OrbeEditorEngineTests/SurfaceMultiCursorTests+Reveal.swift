import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

extension SurfaceMultiCursorTests {
  private func opened(_ word: String, at rows: Set<Int>) throws -> Opened {
    let text = (0..<300).map { rows.contains($0) ? word : "x" }.joined(separator: "\n") + "\n"
    let opened = try open(text, name: "a.txt", size: CGSize(width: 800, height: 604))
    _ = host(opened, size: CGSize(width: 800, height: 604))
    return opened
  }

  private func place(_ opened: Opened, _ cursors: [Cursor]) {
    opened.surface.inputScope {
      opened.surface.editor.select(
        CursorList(cursors[0], others: Array(cursors.dropFirst())), reveal: .none)
    }
  }

  func testAddingTheNextOccurrenceCentersItOnlyWhenHidden() throws {
    let near = try opened("needle", at: [0, 5, 200])
    let text = near.document.text
    place(near, [.selecting(NSRange(location: 0, length: 6))])
    near.surface.placed.view.addSelectionToNextFindMatch(nil)
    XCTAssertEqual(near.surface.viewportLines.first, 0, "見えている一致では動かない")
    near.surface.placed.view.addSelectionToNextFindMatch(nil)
    XCTAssertEqual(near.surface.cursorSelections.last?.location, text.lineStart(200))
    let (first, visible) = near.surface.viewportLines
    XCTAssertEqual(first + visible / 2, 200.5, accuracy: 0.01, "画面外の一致は中央へ")
  }

  func testInsertingCursorsRevealsTheOuterMostCursor() throws {
    let opened = try opened("x", at: [])
    let surface = opened.surface
    let text = opened.document.text
    place(opened, [Cursor(text.lineStart(100))])
    surface.scroll(toFirstLine: 100)
    surface.placed.view.insertCursorAbove(nil)
    XCTAssertEqual(surface.viewportLines.first, 99, accuracy: 0.01, "上に足したカーソルの行まで")
    let visible = surface.viewportLines.visible
    surface.scroll(toFirstLine: 100 - visible + 1)
    let before = surface.viewportLines.first
    surface.placed.view.insertCursorBelow(nil)
    XCTAssertGreaterThan(surface.viewportLines.first, before, "下に足したカーソルの行まで")
    XCTAssertLessThanOrEqual(surface.viewportLines.first, 101)
  }

  func testOptionClickDoesNotJumpToAHiddenPrimary() throws {
    let opened = try opened("x", at: [])
    place(opened, [Cursor(opened.document.text.lineStart(200))])
    try click(opened, row: 1, column: 0, flags: .option)
    XCTAssertEqual(opened.surface.cursorSelections.count, 2)
    XCTAssertEqual(opened.surface.viewportLines.first, 0)
  }

  func testTypingRevealsThePrimaryCaret() throws {
    let opened = try opened("x", at: [])
    let text = opened.document.text
    place(opened, [Cursor(text.lineStart(200)), Cursor(text.lineStart(1))])
    opened.surface.placed.view.insertText("y")
    let (first, visible) = opened.surface.viewportLines
    XCTAssertLessThanOrEqual(first, 200)
    XCTAssertGreaterThan(first + visible, 200, "主の行が見える")
  }
}
