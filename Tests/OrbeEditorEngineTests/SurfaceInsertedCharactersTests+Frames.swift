import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

/// 差し込みのある行に重ねる印と、打鍵や置き直しの後のコマ。壊れると、未確定の下線が消えた字に掛かる・キャレットが打つ所と
/// 反対の側に出る・打鍵でずれた差し込みが前の位置に残り、替わった差し込みが前の字のまま残る。
extension SurfaceInsertedCharactersTests {
  /// 重ねた図形の左右の端の桁（半角。いちばん近い桁へ丸める）——字の下の地と、字の上の下線・キャレット・落とす位置の印。
  private func overlays(_ opened: Opened) throws -> (under: [[Float]], over: [[Float]]) {
    _ = try pixelShot(opened)
    let id = opened.surface.id
    let cell = Float(opened.surface.config.cell)
    let left = Float(opened.surface.surfaceLayout.column)
    return RenderThread.shared.performAndWait { renderer in
      guard let frame = renderer.slot(id)?.builder else { return ([], []) }
      let columns = { (shapes: [ShapeInstance]) in
        shapes.map { shape in
          [shape.rect.x, shape.rect.x + shape.rect.z].map { (($0 / 2 - left) / cell).rounded() }
        }
      }
      return (columns(frame.overlays.under), columns(frame.overlays.over))
    }
  }

  /// 途中に差し込みのある未確定の地と文節の下線は、差し込んだ字に掛からない。
  func testMarkedTextSkipsTheInsertion() throws {
    let opened = try opened(
      "abcdef\n", source: ["XYZXYZ"], inserting(0..<6, ofLine: 0, at: 3..<3, line: 0))
    fakeInputMethod(opened)
    replay([.mark("bcw", replacement: NSRange(location: 1, length: 3))], on: opened)
    XCTAssertEqual(try overlays(opened).under, [[1, 3], [9, 10]], "地")
    let clause = NSAttributedString(
      string: "bcw",
      attributes: [.markedClauseSegment: 0, .underlineStyle: NSUnderlineStyle.single.rawValue])
    replay([.markAttributed(clause, selected: NSRange(location: 3, length: 0))], on: opened)
    XCTAssertEqual(try overlays(opened).over, [[1, 3], [9, 10]], "下線")
  }

  /// キャレットは、差し込みの前と後ろのうち立っている側に描く。落とす位置の印は、落とした字が入る側（後ろ）に描く。
  func testCaretsAndTheDropIndicatorAreDrawnOnTheirSide() throws {
    let opened = try opened(
      "abcdef\n", source: ["XYZXYZ"], inserting(0..<6, ofLine: 0, at: 3..<3, line: 0))
    let surface = opened.surface
    surface.write { $0.drop = 3 }
    XCTAssertEqual(Set(try overlays(opened).over), [[9, 9]], "落とす位置")
    surface.write { $0.drop = nil }
    surface.setCaretBlinks(false)
    surface.updateFocus(true)
    for (cursor, column) in [(Cursor(3, upstream: true), Float(3)), (Cursor(3), 9)] {
      surface.inputScope { surface.editor.select(CursorList(cursor), reveal: .none) }
      XCTAssertEqual(try overlays(opened).over, [[column, column]], "\(cursor)")
    }
  }

  /// 本文 `body` の行 0 に、出どころ `source` の行 `line` の先頭の 3 字を列 `column` で差し込んだ面。
  private func inserted(
    _ body: String, source: InsertedText, line: Int = 0, at column: Int, wraps: Bool = true
  ) throws -> Opened {
    let opened = try open(body, name: "a.txt", size: size, wraps: wraps)
    place(source, line: line, at: column, on: opened)
    return opened
  }

  private func place(_ source: InsertedText, line: Int, at column: Int, on opened: Opened) {
    opened.surface.setPresentation(
      inline,
      rows: SurfaceRows(
        sources: [source],
        insertedCharacters: inserting(0..<3, ofLine: line, at: column..<column, line: 0)))
  }

  private func source(_ lines: [String]) -> InsertedText {
    let source = InsertedText()
    _ = source.lines(lines)
    return source
  }

  private func assertSameFrame(_ opened: Opened, _ expected: Opened, _ label: String) throws {
    XCTAssertTrue(try pixelShot(opened).bytes == pixelShot(expected).bytes, label)
  }

  /// 差し込みの前に字を打つと、次のコマで、差し込みは打った字の分だけ後ろに描かれる。
  func testTypingBeforeAnInsertionMovesItInTheNextFrame() throws {
    for wraps in [true, false] {
      let opened = try inserted("abcdef\n", source: source(["XYZ"]), at: 3, wraps: wraps)
      _ = try pixelShot(opened)
      opened.surface.editor.perform(.insert("n"))
      XCTAssertEqual(text(opened.document), "nabcdef\n", "前提")
      let expected = try inserted("nabcdef\n", source: source(["XYZ"]), at: 4, wraps: wraps)
      try assertSameFrame(opened, expected, "折り返し \(wraps)")
    }
  }

  /// 字を取る範囲が同じでも、出どころか、出どころの行が替われば、次のコマは新しい字を描く。
  func testAnInsertionTakenFromElsewhereIsRedrawn() throws {
    let opened = try inserted("abcdef\n", source: source(["XYZ", "JKL"]), at: 3)
    _ = try pixelShot(opened)
    let renewed = source(["QRS", "JKL"])
    place(renewed, line: 0, at: 3, on: opened)
    try assertSameFrame(
      opened, inserted("abcdef\n", source: source(["QRS"]), at: 3), "別の出どころ")
    opened.surface.setInsertedCharacters(inserting(0..<3, ofLine: 1, at: 3..<3, line: 0))
    try assertSameFrame(
      opened, inserted("abcdef\n", source: source(["JKL"]), at: 3), "別の行")
  }
}
