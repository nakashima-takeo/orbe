import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

final class RowLayoutTests: XCTestCase {
  private let lineHeight = 18.0

  private func layout() -> RowLayout {
    var rows = RowLayout(lineHeight: lineHeight)
    rows.replace(
      [
        .init(line: 2, content: .lines([InsertedLine(), InsertedLine()])),
        .init(line: 5, content: .zone(ObjectIdentifier(NSObject())), height: 30),
        .init(line: 10, content: .lines([InsertedLine()])),
      ], spans: [], wrapping: nil)
    return rows
  }

  func testWithoutInsertionsEveryFormulaIsRowTimesLineHeight() {
    let rows = RowLayout(lineHeight: lineHeight)
    for row in [0, 1, 7, 999] {
      XCTAssertEqual(rows.y(ofLine: row), Double(row) * lineHeight)
      XCTAssertEqual(rows.y(ofLine: row, scale: 2), Double(row) * (lineHeight * 2))
      XCTAssertEqual(rows.unit(ofLine: row), Double(row))
    }
    XCTAssertEqual(rows.item(atY: 18 * 4.5), .line(4, segment: 0))
    XCTAssertEqual(rows.item(atY: -3), .line(-1, segment: 0), "上の外は負の行")
    XCTAssertEqual(rows.lastTop(lineCount: 100), 99 * lineHeight)
    XCTAssertEqual(rows.contentLines(lineCount: 100), 100)
    XCTAssertEqual(rows.totalHeight(lineCount: 100), 100 * lineHeight)
    XCTAssertEqual(rows.firstUnit(atY: 18 * 3 + 9, lineCount: 100), 3.5)
    XCTAssertEqual(rows.lines(from: 18 * 2.5, to: 18 * 7, lineCount: 100), 2...7)
  }

  func testLinesAreLaidBelowTheBlocksAboveThem() {
    let rows = layout()
    XCTAssertEqual(rows.y(ofLine: 1), 18)
    XCTAssertEqual(rows.y(ofLine: 2), 2 * 18 + 36, "境 2 の塊は行 2 の上")
    XCTAssertEqual(rows.top(ofBlock: 0), 2 * 18)
    XCTAssertEqual(rows.y(ofLine: 5), 5 * 18 + 36 + 30)
    XCTAssertEqual(rows.unit(ofLine: 5), 5 + 66.0 / 18)
    XCTAssertEqual(rows.item(atY: 2 * 18 + 10), .block(0))
    XCTAssertEqual(rows.item(atY: 2 * 18 + 36), .line(2, segment: 0))
    XCTAssertEqual(rows.item(atY: rows.top(ofBlock: 1) + 29), .block(1))
    XCTAssertEqual(rows.line(atY: rows.top(ofBlock: 1) + 29), 5, "塊の上は次の文書の行")
    XCTAssertEqual(rows.lines(from: 2 * 18 + 5, to: 2 * 18 + 40, lineCount: 10), 2...2)
    XCTAssertNil(rows.lines(from: 2 * 18 + 5, to: 2 * 18 + 30, lineCount: 10), "塊だけが見えている")
    XCTAssertEqual(rows.blocks(from: 0, to: 2 * 18 + 1), 0..<1)
    XCTAssertEqual(rows.blocks(from: 2 * 18 + 36, to: rows.y(ofLine: 5)), 1..<2)
  }

  func testAPositionSurvivesTheRoundTripThroughY() {
    let rows = layout()
    let positions =
      [
        RowPosition(line: 2, offset: -2), RowPosition(line: 5, offset: -2),
        .init(line: 5, offset: -1), .init(line: 10, offset: -1),
      ]
      + (0..<10).map { RowPosition(line: $0) }
    for position in positions {
      let y = rows.unit(of: position, lineCount: 10) * lineHeight
      XCTAssertEqual(rows.position(atY: y, lineCount: 10), position, "\(position)")
    }
  }

  func testAPositionSurvivesTheRoundTripThroughTheReadingPosition() {
    let text = TextRope(
      Array(repeating: String(repeating: "x", count: 30), count: 10).joined(separator: "\n"))
    let threeSegments = WrappedLine(starts: [10, 20], indent: 0, ends: [11, 21])
    var lines = LineWraps(lines: (0..<10).map { $0 == 3 ? threeSegments : nil })
    _ = lines.setBlankSegments(3..<4, [BlankRun(lines: 1, each: 2)])
    var rows = RowLayout(lineHeight: lineHeight)
    rows.replace(
      [
        .init(line: 2, content: .lines([InsertedLine(), InsertedLine()])),
        .init(line: 5, content: .zone(ObjectIdentifier(NSObject())), height: 30),
        .init(line: 10, content: .lines([InsertedLine()])),
      ], spans: [],
      wrapping: RowLayout.Wrapping(
        width: 100, tabWidth: 28, version: 0, lines: lines,
        inserted: LineWraps(lines: [nil, nil, nil])))
    let positions = [
      RowPosition(line: 2, offset: -2): "差し込んだ行の中",
      RowPosition(line: 5, offset: -1): "絵の差し込みの中",
      RowPosition(line: 10, offset: -1): "最終行の後の差し込みの中",
      RowPosition(line: 3, offset: 1): "折り返した行の途中の段",
      RowPosition(line: 3, offset: 4): "字の無い段",
    ]
    for (position, message) in positions {
      XCTAssertEqual(
        rows.position(ofReading: rows.reading(of: position, in: text), in: text), position, message)
    }
  }

  func testTheReadingPositionSkipsTheInsertedCharacters() {
    let text = TextRope(
      Array(repeating: String(repeating: "x", count: 30), count: 3).joined(separator: "\n"))
    let fiveSegments = WrappedLine(
      starts: [10, 20, 30, 40], indent: 0, ends: [11, 21, 31, 41])
    var rows = RowLayout(lineHeight: lineHeight)
    rows.replace(
      [], spans: [],
      wrapping: RowLayout.Wrapping(
        width: 100, tabWidth: 28, version: 0, lines: LineWraps(lines: [nil, fiveSegments, nil]),
        inserted: LineWraps(lines: [])))
    var characters = InsertedCharacters()
    characters.document.append(
      .init(line: 1, source: 0, sourceLine: 0), [.init(columns: 5..<5, text: 0..<12, style: 0)])
    rows.updateInsertedCharacters {
      $0.place(
        characters, characters.changes(from: InsertedCharacters()), in: text,
        sources: [TextRope("removed text")], renewed: [])
      return true
    }
    let position = RowPosition(line: 1, offset: 2)
    let reading = rows.reading(of: position, in: text)
    XCTAssertEqual(
      reading, ReadingPosition(offset: text.lineStart(1) + 8), "3 段目の頭の字の、本文の位置")
    XCTAssertEqual(rows.position(ofReading: reading, in: text), position, "同じ段に戻る")
  }

  func testALineRowCountsOnlyTheInsertedLinesOfTheBlock() {
    var rows = RowLayout(lineHeight: lineHeight)
    rows.replace(
      [
        .init(line: 4, content: .lines([InsertedLine(), InsertedLine()])),
        .init(line: 4, content: .zone(ObjectIdentifier(NSObject())), height: 45),
        .init(line: 4, content: .lines([InsertedLine()])),
      ], spans: [], wrapping: nil)
    let total = (36.0 + 45 + 18) / lineHeight
    XCTAssertEqual(rows.lineRow(of: .head(of: 4)), LineRow(line: 4, offset: -3))
    XCTAssertEqual(
      rows.lineRow(of: RowPosition(line: 4, offset: Int((1.5 - total).rounded(.up)))),
      LineRow(line: 4, offset: -2), "2 つ目の差し込んだ行")
    XCTAssertEqual(
      rows.lineRow(of: RowPosition(line: 4, offset: -2)), LineRow(line: 4, offset: -1),
      "絵の差し込みの中は、その下の差し込んだ行")
    XCTAssertEqual(rows.lineRow(of: RowPosition(line: 4, offset: 0)), LineRow(line: 4))
    for offset in -3 ... -1 {
      let row = LineRow(line: 4, offset: offset)
      XCTAssertEqual(rows.lineRow(of: rows.position(ofLineRow: row)), row, "\(row)")
    }
    XCTAssertEqual(
      rows.position(ofLineRow: LineRow(line: 4, offset: -1)), RowPosition(line: 4, offset: -1))
  }

  func testALineRowSurvivesFractionalZoneHeights() {
    for heights in [[40.0], [96, 125.4]] {
      var rows = RowLayout(lineHeight: lineHeight)
      var blocks: [RowLayout.Block] = [
        .init(line: 4, content: .lines([InsertedLine(), InsertedLine()]))
      ]
      for height in heights {
        blocks.append(.init(line: 4, content: .zone(ObjectIdentifier(NSObject())), height: height))
      }
      blocks.append(
        .init(line: 4, content: .lines([InsertedLine(), InsertedLine(), InsertedLine()])))
      rows.replace(blocks, spans: [], wrapping: nil)
      for offset in -5 ... -1 {
        let row = LineRow(line: 4, offset: offset)
        XCTAssertEqual(rows.lineRow(of: rows.position(ofLineRow: row)), row, "\(heights) \(row)")
        let y = rows.unit(ofLineRow: row) * lineHeight
        XCTAssertEqual(rows.lineRow(atY: y, lineCount: 10), row, "\(heights) \(row)")
      }
    }
  }

  func testLineRowAtYUsesTheFoldStartAndClampsToTheFirstAndLastSegments() {
    let wrapped = WrappedLine(starts: [10, 20], indent: 0, ends: [11, 21])
    var rows = RowLayout(lineHeight: lineHeight)
    rows.setBandHeight(23)
    rows.replace(
      [.init(line: 1, content: .rowBand(0), height: 25)], spans: [], folds: [2..<4],
      wrapping: RowLayout.Wrapping(
        width: 100, tabWidth: 28, version: 0,
        lines: LineWraps(lines: [nil, nil, nil, nil, wrapped]), inserted: LineWraps(lines: [])))
    XCTAssertEqual(rows.lineRow(atY: -1, lineCount: 5), LineRow(line: 0))
    XCTAssertEqual(rows.lineRow(atY: rows.top(ofBlock: 0), lineCount: 5), LineRow(line: 1))
    XCTAssertEqual(rows.lineRow(atY: rows.top(ofBand: 0), lineCount: 5), LineRow(line: 2))
    XCTAssertEqual(
      rows.lineRow(atY: rows.y(ofSegment: 1, line: 4), lineCount: 5), LineRow(line: 4, segment: 1))
    XCTAssertEqual(rows.lineRow(atY: 1000, lineCount: 5), LineRow(line: 4, segment: 2))
  }

  func testTheEndIsTheTopOfTheLastItem() {
    let rows = layout()
    XCTAssertEqual(rows.lastTop(lineCount: 10), 10 * 18 + 36 + 30)
    XCTAssertEqual(rows.contentLines(lineCount: 10), 10 + 66.0 / 18 + 1)
    XCTAssertEqual(rows.totalHeight(lineCount: 10), 10 * 18 + 36 + 30 + 18)
    XCTAssertEqual(rows.item(atY: rows.lastTop(lineCount: 10) + 1), .block(2))
    XCTAssertEqual(
      rows.item(atY: rows.totalHeight(lineCount: 10)), .line(10, segment: 0), "最後の項目より下")
  }

  func testTheEndReachesTheBottomOfATallTrailingZone() {
    var rows = RowLayout(lineHeight: lineHeight)
    rows.replace(
      [.init(line: 10, content: .zone(ObjectIdentifier(NSObject())), height: 500)], spans: [],
      wrapping: nil)
    XCTAssertEqual(rows.lastTop(lineCount: 10), 10 * 18 + 500 - 18)
    XCTAssertEqual(rows.contentLines(lineCount: 10), 10 + 500.0 / 18, accuracy: 1e-9)
    XCTAssertEqual(rows.lastTop(lineCount: 10) + lineHeight, rows.totalHeight(lineCount: 10))
  }

  func testLineSpansIndexTheLinesAndTheLargestOtherNumber() {
    var rows = RowLayout(lineHeight: lineHeight)
    let inserted = RowLayout.Block(line: 4, content: .lines([InsertedLine(line: 99)]))
    rows.replace(
      [inserted],
      spans: [
        LineSpan(line: 2, style: 0, otherNumber: 10), LineSpan(line: 5, otherNumber: 300),
        LineSpan(line: 9, style: 1, otherNumber: 20),
      ], wrapping: nil)
    XCTAssertEqual(
      [1, 2, 4, 5, 8, 9, 30].map { rows.span(containing: $0) }, [nil, 0, 0, 1, 1, 2, 2])
    XCTAssertEqual([1, 2, 4, 5, 9].map { rows.style(ofLine: $0) }, [nil, 0, 0, nil, 1])
    XCTAssertEqual([1, 4, 8, 9, 12].map { rows.otherNumber(ofLine: $0) }, [nil, 12, 303, 20, 23])
    XCTAssertEqual(rows.otherNumberMax(lineCount: 12), 303, "途中の区間の終わり")
    XCTAssertEqual(rows.otherNumberMax(lineCount: 400), 410, "最後の区間の最終行")
    rows.replace(
      [inserted], spans: [LineSpan(line: 5, otherNumber: 30), LineSpan(line: 9, otherNumber: 20)],
      wrapping: nil)
    XCTAssertEqual(rows.otherNumberMax(lineCount: 12), 100, "差し込んだ行")
    XCTAssertEqual(rows.otherNumberMax(lineCount: 9), 100, "最後の区間に行が無い")
  }

  func testInsertedLinesOfAWrappingLayoutHaveSegments() {
    let threeSegments = WrappedLine(starts: [10, 20], indent: 0, ends: [11, 21])
    var rows = RowLayout(lineHeight: lineHeight)
    rows.replace(
      [
        .init(line: 2, content: .lines([InsertedLine(line: 0), InsertedLine(line: 1)])),
        .init(line: 2, content: .zone(ObjectIdentifier(NSObject())), height: 30),
        .init(line: 5, content: .lines([InsertedLine()])),
      ], spans: [],
      wrapping: RowLayout.Wrapping(
        width: 100, tabWidth: 28, version: 0,
        lines: LineWraps(lines: Array(repeating: nil, count: 10)),
        inserted: LineWraps(lines: [threeSegments, nil, nil])))
    XCTAssertEqual(rows.heights, [4 * lineHeight, 30, lineHeight])
    XCTAssertEqual(rows.y(ofLine: 2), 2 * lineHeight + 4 * lineHeight + 30)
    let top = rows.top(ofBlock: 0)
    let at = { (y: Double) in
      let found = rows.inserted(atY: y, block: 0)
      return [found.line, found.segment]
    }
    XCTAssertEqual(at(top + 2.5 * lineHeight), [0, 2], "1 つ目の差し込んだ行の 3 段目")
    XCTAssertEqual(
      rows.lineRow(atY: top + 2 * lineHeight, lineCount: 10),
      LineRow(line: 2, offset: -2, segment: 2))
    XCTAssertEqual(at(top + 3.5 * lineHeight), [1, 0])
    let extent = rows.extent(of: .inserted(block: 0, line: 0))
    XCTAssertEqual([extent.top, extent.bottom], [top, top + 3 * lineHeight], "行の全部の段")
    for row in [
      LineRow(line: 2, offset: -2), LineRow(line: 2, offset: -2, segment: 1),
      LineRow(line: 2, offset: -2, segment: 2), LineRow(line: 2, offset: -1),
      LineRow(line: 5, offset: -1),
    ] {
      XCTAssertEqual(rows.lineRow(of: rows.position(ofLineRow: row)), row, "\(row)")
    }
    XCTAssertEqual(
      rows.position(ofLineRow: LineRow(line: 2, offset: -1, segment: 5)),
      rows.position(ofLineRow: LineRow(line: 2, offset: -1)), "1 段の行の段は 0 で止まる")
    XCTAssertEqual(
      rows.position(ofLineRow: LineRow(line: 3, segment: 4)), RowPosition(line: 3),
      "文書の行を指す座標を位置に直すと、行の中の段がその行の段の数以上なら、最後の段になる")
    rows.setHeights([1: 45])
    XCTAssertEqual(rows.heights, [4 * lineHeight, 45, lineHeight], "差し込んだ行の段は引き継ぐ")
    rows.setWrapping(nil)
    XCTAssertEqual(rows.heights, [2 * lineHeight, 45, lineHeight], "折り返さなければ行の数 × 行高")
  }
}
