import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

extension SurfacePairTests {
  func testPlacingUnchangedInsertionsRealignsOnlyTheLinesEditedWithTwoCursors() throws {
    let lengths = Array(repeating: 10, count: 400)
    let both = try pair(text(lengths), text(lengths))
    let (left, right) = (both.left.surface, both.right.surface)
    let pads = [RowInsertion(line: 350, content: .lines([InsertedLine(style: 0)]))]
    left.setRows(SurfaceRows(insertions: pads))
    right.setRows(SurfaceRows(insertions: pads))
    let lines = both.right.document.text
    right.inputScope {
      right.editor.select(
        CursorList(Cursor(lines.lineStart(5)), others: [Cursor(lines.lineStart(300))]),
        reveal: .none)
    }
    let changed = SurfaceRows(
      insertions: pads,
      spans: [
        LineSpan(line: 5, style: 1), LineSpan(line: 6), LineSpan(line: 300, style: 1),
        LineSpan(line: 301),
      ])
    var span: RowLayout.PairSpan?
    right.input {
      right.editor.perform(.insert("x"))
      left.setRows(changed)
      right.setRows(changed)
      span = Unpaired.span(
        right.transaction?.unpaired ?? Unpaired(), left.transaction?.unpaired ?? Unpaired(),
        counts: (right.rows.itemCount, left.rows.itemCount))
    }
    XCTAssertEqual(right.cursorSelections.count, 2, "前提: 2 本のカーソルで打った")
    XCTAssertEqual(span, .items([5..<6, 300..<301]))
    assertPaired(both)
  }

  func testPlacingAnAddedPadAtTheHeadOfANewFileRealignsOnlyTheHead() throws {
    let count = 40
    let both = try pair("", text(Array(repeating: 10, count: count)))
    let (left, right) = (both.left.surface, both.right.surface)
    let pads = { (count: Int) in
      SurfaceRows(
        insertions: [
          RowInsertion(
            line: 0, content: .lines(Array(repeating: InsertedLine(style: 0), count: count)))
        ])
    }
    left.setRows(pads(count - 1))
    right.selectedRange = NSRange(location: 0, length: 0)
    var span: RowLayout.PairSpan?
    right.input {
      right.editor.perform(.insert("\n"))
      left.setRows(pads(count))
      right.setRows(SurfaceRows())
      span = Unpaired.span(
        right.transaction?.unpaired ?? Unpaired(), left.transaction?.unpaired ?? Unpaired(),
        counts: (right.rows.itemCount, left.rows.itemCount))
    }
    XCTAssertEqual(span, .items([0..<2]))
    assertPaired(both)
  }

  func testPlacingAnAddedPadRealignsUpToThePad() throws {
    let lengths = Array(repeating: 10, count: 40)
    let both = try pair(text(lengths), text(lengths))
    let (left, right) = (both.left.surface, both.right.surface)
    let pads = [RowInsertion(line: 30, content: .lines([InsertedLine(style: 0)]))]
    left.setRows(SurfaceRows(insertions: pads))
    right.setRows(SurfaceRows(insertions: pads))
    right.selectedRange = NSRange(location: both.right.document.text.lineStart(5) + 2, length: 0)
    var span: RowLayout.PairSpan?
    right.input {
      right.editor.perform(.insert("\n"))
      left.setRows(
        SurfaceRows(
          insertions: [RowInsertion(line: 6, content: .lines([InsertedLine(style: 0)]))] + pads))
      right.setRows(
        SurfaceRows(
          insertions: [RowInsertion(line: 31, content: .lines([InsertedLine(style: 0)]))],
          spans: [LineSpan(line: 5, style: 1), LineSpan(line: 7)]))
      span = Unpaired.span(
        right.transaction?.unpaired ?? Unpaired(), left.transaction?.unpaired ?? Unpaired(),
        counts: (right.rows.itemCount, left.rows.itemCount))
    }
    XCTAssertEqual(span, .items([5..<7]))
    assertPaired(both)
  }
}
