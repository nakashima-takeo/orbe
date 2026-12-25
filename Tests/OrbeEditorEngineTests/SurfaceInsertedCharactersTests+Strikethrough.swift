import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

/// 差し込んだ字の取り消し線。壊れると、diff の消えた字の線が、折り返した段に出ない・字に隠れて途切れる・地とずれる。
extension SurfaceInsertedCharactersTests {
  /// 取り消し線は、差し込んだ字が折り返しても段ごとに地と同じ幅で、段の縦の中央に引く。字の上に描くので、字と重なる所でも
  /// 線の色が途切れない。
  func testTheStrikethroughCrossesTheGlyphsOnEverySegment() throws {
    let removed = long("old", words: 24)
    let opened = try open("let new = 1\n", name: "a.txt", size: size)
    _ = host(opened, size: size)
    let source = InsertedText()
    _ = source.lines([removed])
    var presentation = inline
    presentation.characterStyles = [
      CharacterStyle(
        background: .clear, strikethrough: NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1))
    ]
    opened.surface.setPresentation(
      presentation,
      rows: SurfaceRows(
        sources: [source],
        insertedCharacters: inserting(0..<removed.utf16.count, ofLine: 0, at: 4..<4, line: 0)))
    let shot = try pixelShot(opened)
    let id = opened.surface.id
    let shapes = try XCTUnwrap(
      RenderThread.shared.performAndWait { $0.slot(id)?.builder.characterShapes })
    let sorted = { (shapes: [ShapeInstance]) in shapes.map(\.rect).sorted { $0.y < $1.y } }
    let (strikes, grounds) = (sorted(shapes.over), sorted(shapes.under))
    XCTAssertGreaterThan(strikes.count, 2, "前提: 差し込みが折り返す")
    XCTAssertEqual(strikes.count, grounds.count)
    for (line, area) in zip(strikes, grounds) {
      XCTAssertEqual([line.x, line.z], [area.x, area.z], "地と同じ幅")
      XCTAssertEqual(line.w, 2, "1pt の線（2 倍の画面）")
      XCTAssertEqual(line.y + line.w / 2, area.y + area.w / 2, accuracy: 0.5, "段の縦の中央")
      let colors = Set(
        (Int(line.x)..<Int(line.x + line.z)).map {
          shot.rgb(CGFloat($0) / 2, CGFloat(line.y) / 2)
        })
      XCTAssertEqual(colors.count, 1, "字の上に、線が途切れずに出る")
    }
  }
}
