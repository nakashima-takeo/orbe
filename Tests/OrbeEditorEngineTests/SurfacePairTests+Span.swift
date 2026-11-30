import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

/// 取引の中で変わった対だけを揃え直す——壊れると、並列の差分で字を打つたびに、打った行から文書の末尾までの対を辿る
/// （高さは変わらないので見た目には出ず、打鍵が本文の長さに比例して遅くなる）。
extension SurfacePairTests {
  /// 文脈の行で字を打ち、同じ取引で、差し込みの変わらない並び（区間の見え方だけが変わる）を 2 面に置き直しても、揃え直す
  /// 対は打った行だけ。
  func testPlacingUnchangedInsertionsRealignsOnlyTheEditedLine() throws {
    let lengths = Array(repeating: 10, count: 40)
    let both = try pair(text(lengths), text(lengths))
    let (left, right) = (both.left.surface, both.right.surface)
    let pads = [RowInsertion(line: 30, content: .lines([InsertedLine(style: 0)]))]
    left.setRows(SurfaceRows(insertions: pads))
    right.setRows(SurfaceRows(insertions: pads))
    right.selectedRange = NSRange(location: both.right.document.text.lineStart(5), length: 0)
    let changed = SurfaceRows(
      insertions: pads, spans: [LineSpan(line: 5, style: 1), LineSpan(line: 6)])
    var span: RowLayout.PairSpan?
    right.input {
      right.editor.perform(.insert("x"))
      left.setRows(changed)
      right.setRows(changed)
      span = Unpaired.span(
        right.transaction?.unpaired ?? Unpaired(), left.transaction?.unpaired ?? Unpaired(),
        counts: (right.rows.itemCount, left.rows.itemCount))
    }
    XCTAssertEqual(left.rows.spans, changed.spans, "前提: 左の面も並びを置き直した")
    XCTAssertEqual(span, .items([5..<6]))
    assertPaired(both)
  }

  /// 2 本のカーソルで離れた 2 行に字を打ち、同じ取引で、差し込みの変わらない並び（区間の見え方だけが変わる）を 2 面に
  /// 置き直しても、揃え直す対は打った 2 行だけ（間の対は辿らない）。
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

  /// 新しいファイルの並列（左は全部が詰め物）の先頭で Enter を打ち、同じ取引で左の詰め物を 1 つ増やして置き直しても、
  /// 揃え直す対は打った所だけ（増えた詰め物を末尾に足したことにして、末尾までの対を辿らない）。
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

  /// 詰め物を 1 つ足す置き直しは、足した項目から、項目の数の増減が左右で同じ所までを揃え直す（打った行より上と、
  /// 足した詰め物より下の対は、前と同じ 2 項目のまま）。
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
