import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

extension SurfaceInsertedCharactersTests {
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
