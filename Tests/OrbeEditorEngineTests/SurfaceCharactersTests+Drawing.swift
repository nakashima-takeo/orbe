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

  /// 地は範囲の字の幅だけ、行の高さいっぱいに出て、見え方が色を置き換える役割の字は、範囲の中だけで色が替わる——文書の行でも、
  /// 折り返した行の後ろの段でも、出どころの行を指す差し込んだ行でも。
  func testTheGroundAndTheInkCoverExactlyTheRange() throws {
    let long = "let b = \"" + (0..<200).map { "w\($0)" }.joined(separator: " ") + "\""
    let opened = try open("let a = \"one two\"\n\(long)\n", size: CGSize(width: 600, height: 600))
    let surface = opened.surface
    let source = InsertedText()
    let inserted = source.lines(["skipped", "one two"])
    _ = source.setRole(.string, line: 1)
    let later = (long as NSString).range(of: "w150")
    let first = SurfaceCharacters.Rows.of([0: 9..<12, 1: later.location..<NSMaxRange(later)])
    surface.setPresentation(
      SurfacePresentation(
        showsMinimap: false, showsMarks: false,
        characterStyles: [
          CharacterStyle(background: .black),
          CharacterStyle(
            background: NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1),
            roleColors: [.string: NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)]),
        ]),
      rows: SurfaceRows(
        insertions: [RowInsertion(line: 1, content: .lines([inserted[1]]))], sources: [source],
        characters: SurfaceCharacters(document: first, sources: [.of([1: 0..<3])])))
    let wrap = try XCTUnwrap(surface.rows.wrap(ofLine: 1), "前提: 行 1 は折り返す")
    let segment = wrap.segment(containing: later.location)
    XCTAssertGreaterThan(segment, 0, "前提: 範囲は後ろの段")

    let shot = try pixelShot(opened)
    let (config, left) = (surface.config, surface.surfaceLayout.text.minX)
    let places = [
      Place(name: "文書の行", x: left + 9 * config.cell, top: surface.rows.y(ofLine: 0), length: 3),
      Place(
        name: "折り返した行の後ろの段",
        x: left + CGFloat(wrap.indent) + CGFloat(later.location - wrap.start(of: segment))
          * config.cell,
        top: surface.rows.y(ofSegment: segment, line: 1), length: later.length),
      Place(name: "差し込んだ行", x: left, top: surface.rows.top(ofBlock: 0), length: 3),
    ]
    let blue = [0, 0, 255]
    for place in places {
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
}

extension SurfaceCharacters.Rows {
  /// 行ごとに 1 つずつ、見え方 1 の範囲を持つ行の列。
  fileprivate static func of(_ ranges: KeyValuePairs<Int, Range<Int>>) -> Self {
    var rows = Self()
    for (line, columns) in ranges {
      rows.append(
        SurfaceCharacters.Row(line: line), [SurfaceCharacters.Span(columns: columns, style: 1)])
    }
    return rows
  }
}
