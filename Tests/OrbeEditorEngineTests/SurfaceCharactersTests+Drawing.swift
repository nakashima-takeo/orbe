import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

/// 字の範囲の描画。壊れると、diff の変わった字の地が別の字に付く・折り返した行や差し込んだ行（「すべての変更」の重なり）で
/// 地がずれるか消える・濃い地の上の字が、構文の色のまま残って読みにくい。
extension SurfaceCharactersTests {
  /// 範囲を描くはずの所——左端の x、段の上端の y（本文の座標）、字数。
  private struct Place {
    let name: String
    let x: CGFloat
    let top: Double
    let length: Int
  }

  /// 地は範囲の字の幅だけ、行の高さいっぱいに出て、見え方が色を置き換える役割の字は、範囲の中だけで色が替わる——1 行に範囲が
  /// いくつあっても、折り返した行の段をまたいでも、後ろの段でも、出どころの行を指す差し込んだ行でも。並びを変えずに範囲だけを
  /// 置き直しても出る。
  func testTheGroundAndTheInkCoverExactlyTheRange() throws {
    let long = "let b = \"" + (0..<200).map { "w\($0)" }.joined(separator: " ") + "\""
    let opened = try open("let a = \"one two\"\n\(long)\n", size: CGSize(width: 600, height: 600))
    let surface = opened.surface
    let source = InsertedText()
    let inserted = source.lines(["skipped", "one two"])
    _ = source.setRole(.string, line: 1)
    let presentation = SurfacePresentation(
      showsMinimap: false, showsMarks: false,
      characterStyles: [
        CharacterStyle(background: .black),
        CharacterStyle(
          background: NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1),
          roleColors: [.string: NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)]),
      ])
    var rows = SurfaceRows(
      insertions: [RowInsertion(line: 1, content: .lines([inserted[1]]))], sources: [source])
    surface.setPresentation(presentation, rows: rows)
    let wrap = try XCTUnwrap(surface.rows.wrap(ofLine: 1), "前提: 行 1 は折り返す")
    let boundary = wrap.start(of: 1).index
    let words = ["w3", "w7", "w150"].map { word in
      let range = (long as NSString).range(of: word)
      return range.location..<NSMaxRange(range)
    }
    rows.characters = SurfaceCharacters(
      document: .of([0: [9..<12], 1: [words[0], words[1], boundary - 2..<boundary + 1, words[2]]]),
      sources: [.of([1: [0..<3]])])
    surface.setPresentation(presentation, rows: rows)

    let shot = try pixelShot(opened)
    let (config, left) = (surface.config, surface.surfaceLayout.text.minX)
    let wrapped = { (name: String, columns: Range<Int>) in
      let segment = wrap.segment(at: ShownOffset(columns.lowerBound))
      let indent = segment > 0 ? CGFloat(wrap.indent) : 0
      let column = columns.lowerBound - wrap.start(of: segment).index
      return Place(
        name: name, x: left + indent + CGFloat(column) * config.cell,
        top: surface.rows.y(ofSegment: segment, line: 1), length: columns.count)
    }
    let places = [
      Place(name: "文書の行", x: left + 9 * config.cell, top: surface.rows.y(ofLine: 0), length: 3),
      wrapped("1 つ目の範囲", words[0]), wrapped("2 つ目の範囲", words[1]),
      wrapped("段をまたぐ範囲の前の段", boundary - 2..<boundary),
      wrapped("段をまたぐ範囲の後ろの段の 1 字", boundary..<boundary + 1),
      wrapped("後ろの段の範囲", words[2]),
      Place(name: "差し込んだ行", x: left, top: surface.rows.top(ofBlock: 0), length: 3),
    ]
    XCTAssertEqual(
      words.map { min(wrap.segment(at: ShownOffset($0.lowerBound)), 2) }, [0, 0, 2],
      "前提: 範囲は先頭の段に 2 つ、段の境に 1 つ、その後ろの段に 1 つ")
    for place in places { assertDrawn(place, in: shot, config, left: left) }
  }

  /// 地と字の色が、`place` の字の幅だけに出ている。
  private func assertDrawn(
    _ place: Place, in shot: PixelShot, _ config: SurfaceConfig, left: CGFloat
  ) {
    let blue = [0, 0, 255]
    let top = config.topInset + CGFloat(place.top)
    let end = place.x + CGFloat(place.length) * config.cell
    for y in [top + 0.5, top + config.lineHeight - 0.5] {
      XCTAssertEqual(shot.rgb(place.x + 1, y), blue, "\(place.name): 範囲の最初の字の地")
      XCTAssertEqual(shot.rgb(end - 1, y), blue, "\(place.name): 範囲の最後の字の地")
      XCTAssertNotEqual(shot.rgb(end + 1, y), blue, "\(place.name): 範囲の後ろには無い")
    }
    if place.x > left {
      XCTAssertNotEqual(shot.rgb(place.x - 1, top + 0.5), blue, "\(place.name): 範囲の前には無い")
    }
    let isRed = { (x: CGFloat) in
      stride(from: top, to: top + config.lineHeight, by: 0.5).contains {
        let rgb = shot.rgb(x, $0)
        return rgb[0] > 180 && rgb[1] < 60 && rgb[2] < 120
      }
    }
    XCTAssertTrue(
      stride(from: place.x, to: end, by: 0.5).contains(where: isRed), "\(place.name): 範囲の字の色")
    XCTAssertFalse(
      stride(from: end, to: end + 4 * config.cell, by: 0.5).contains(where: isRed),
      "\(place.name): 範囲の外の字は元の色")
  }
}

extension SurfaceCharacters.Rows {
  /// 見え方 1 の範囲を行ごとに持つ、行の列。
  fileprivate static func of(_ ranges: KeyValuePairs<Int, [Range<Int>]>) -> Self {
    var rows = Self()
    for (line, columns) in ranges {
      rows.append(
        SurfaceCharacters.Row(line: line),
        columns.map { SurfaceCharacters.Span(columns: $0, style: 1) })
    }
    return rows
  }
}
