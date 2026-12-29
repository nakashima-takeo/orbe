import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

extension SurfaceRowsTests {
  private func anchored(_ text: String? = nil, at boundaries: [Int] = [0, 5]) throws -> Opened {
    let opened = try open(text ?? rows(20), size: CGSize(width: 600, height: 400))
    opened.surface.setPresentation(
      SurfacePresentation(showsMinimap: false),
      rows:
        SurfaceRows(
          insertions: boundaries.map {
            RowInsertion(line: $0, content: .lines([InsertedLine()]))
          }))
    return opened
  }

  private func place(_ opened: Opened, row: Int, column: Int) {
    let text = opened.document.text
    opened.surface.selectedRange = NSRange(location: text.lineStart(row) + column, length: 0)
  }

  func testEnterAtTheEndOfTheLineAboveAndAtTheStartOfTheLineBelowKeepsTheBoundary() throws {
    let opened = try anchored()
    let surface = opened.surface
    let lineEnd = opened.document.text.lineStart(5) - 1 - opened.document.text.lineStart(4)
    place(opened, row: 4, column: lineEnd)
    surface.placed.view.insertNewline(nil)
    XCTAssertEqual(surface.rows.boundaries, [0, 5], "行末の Enter: 絵の差し込みは行 4 の直後に残る")
    place(opened, row: 6, column: 0)
    surface.placed.view.insertNewline(nil)
    XCTAssertEqual(surface.rows.boundaries, [0, 5], "境の下の行の行頭の Enter も動かさない")
    place(opened, row: 4, column: 2)
    surface.placed.view.insertNewline(nil)
    XCTAssertEqual(surface.rows.boundaries, [0, 6], "行 4 を割れば、割れた後の最後の行の後")
    place(opened, row: 0, column: 0)
    surface.placed.view.insertNewline(nil)
    XCTAssertEqual(surface.rows.boundaries, [0, 7], "先頭の境は動かず、下の境は行の増減だけずれる")
    XCTAssertEqual(surface.drawn.rows.boundaries, [0, 7], "描く材料も同じ並び")
  }

  func testDeletingAcrossTheAnchorMovesTheBoundaryAfterTheStartLine() throws {
    let opened = try anchored()
    let surface = opened.surface
    let text = opened.document.text
    surface.selectedRange = NSRange(location: text.lineStart(5) - 1, length: 1)
    surface.placed.view.deleteBackward(nil)
    XCTAssertEqual(surface.rows.boundaries, [0, 5], "付き先から始まる削除では動かない")
    let joined = opened.document.text
    surface.selectedRange = NSRange(
      location: joined.lineStart(2) + 1, length: joined.lineStart(7) - joined.lineStart(2) - 1)
    surface.placed.view.deleteBackward(nil)
    XCTAssertEqual(surface.rows.boundaries, [0, 3], "付き先を消せば、消した区間の始まりの行 2 の後")
    let shorter = opened.document.text
    surface.selectedRange = NSRange(
      location: shorter.lineStart(1) + 1, length: shorter.lineStart(3) - shorter.lineStart(1))
    surface.placed.view.insertText("p\nq\n")
    XCTAssertEqual(opened.document.text.lineCount, shorter.lineCount, "前提: 行の数は変わらない")
    XCTAssertEqual(surface.rows.boundaries, [0, 2], "行の数を変えない置き換えでも、消した区間の始まりの行 1 の後")
  }

  func testTheAnchorOfACRLFLineIsBeforeTheCarriageReturn() throws {
    let opened = try anchored(rows(20).replacingOccurrences(of: "\n", with: "\r\n"))
    let text = opened.document.text
    opened.surface.selectedRange = NSRange(location: text.lineStart(5) - 2, length: 0)
    opened.surface.placed.view.insertNewline(nil)
    XCTAssertTrue(self.text(opened.document).contains("\r\n\r\n"), "前提: CRLF の改行を挿した")
    XCTAssertEqual(opened.surface.rows.boundaries, [0, 5])
  }

  func testRowsPlacedInsideTheEditNoticeAreNotShiftedAgain() throws {
    let opened = try anchored()
    let surface = opened.surface
    var placed: [Int] = []
    opened.document.onTextChange = { [weak document = opened.document] _ in
      guard let document, placed.isEmpty else { return }
      placed = [3, document.text.lineCount]
      surface.setRows(
        SurfaceRows(
          insertions: placed.map {
            RowInsertion(line: $0, content: .lines([InsertedLine()]))
          }))
    }
    place(opened, row: 1, column: 0)
    surface.editor.perform(.insert("one\ntwo\n"))
    XCTAssertEqual(placed.last, 23, "前提: 編集後の写しの行数で置いた")
    XCTAssertEqual(surface.rows.boundaries, placed, "知らせの中で置いた並びは、もうずれない")
    XCTAssertEqual(surface.drawn.rows.boundaries, placed)
  }

  func testEnterWithSeveralCursorsMovesEachBoundaryByItsOwnAnchor() throws {
    let opened = try anchored(at: [0, 5, 10, 15])
    let text = opened.document.text
    let removed = NSRange(
      location: text.lineStart(8) + 2, length: text.lineStart(12) - text.lineStart(8))
    opened.surface.inputScope {
      opened.surface.editor.select(
        CursorList(
          Cursor(text.lineStart(3) - 1),
          others: [Cursor(text.lineStart(5) - 1), .selecting(removed)]),
        reveal: .none)
    }
    opened.surface.placed.view.insertNewline(nil)
    XCTAssertEqual(
      opened.surface.rows.boundaries, [0, 6, 11, 14],
      "行 4 の後は行 2 の改行で 1 つ下へ・行 9 の後は消した区間の始まりの行 8（2 つ下がって 10）の後・行 14 の後は 3 行足して 4 行消した分")
    XCTAssertEqual(opened.surface.drawn.rows.boundaries, [0, 6, 11, 14], "描く材料も同じ並び")
  }
}
