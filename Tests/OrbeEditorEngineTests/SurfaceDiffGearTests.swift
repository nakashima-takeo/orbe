import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

@MainActor
final class SurfaceDiffGearTests: EngineTestCase {
  private let size = CGSize(width: 600, height: 300)
  private let red = NSColor(srgbRed: 0.5, green: 0, blue: 0, alpha: 1)
  private let blue = NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)

  private var inline: SurfacePresentation {
    SurfacePresentation(
      showsMinimap: false, numberColumns: 2, signWidth: 18, showsMarks: false,
      lineStyles: [LineStyle(background: .color(red), sign: "+", signColor: blue)])
  }

  private let isKeyword = { (rgb: [Int]) in rgb[2] > 180 && rgb[0] < 120 && rgb[1] > 120 }

  func testTheGutterLaysOutTwoNumberColumnsAndTheSignColumn() throws {
    let opened = try open(rows(20), size: size)
    let surface = opened.surface
    let code = surface.surfaceLayout.column
    surface.setPresentation(
      inline, rows: SurfaceRows(spans: [LineSpan(line: 0, otherNumber: 123_456)]))
    let config = surface.config
    let wide = ceil(config.numberWidth(123_456 + 20)) + config.gutterTrailingInset
    XCTAssertGreaterThan(wide, config.gutterWidth, "前提: もう一方の番号は最小の幅に収まらない")
    let own = max(config.gutterWidth, ceil(config.numberWidth(21)) + config.gutterTrailingInset)
    XCTAssertEqual(surface.surfaceLayout.column, wide + own + 18)
    XCTAssertEqual(surface.surfaceLayout.text.minX, wide + own + 18)
    surface.setPresentation(.code, rows: SurfaceRows())
    XCTAssertEqual(surface.surfaceLayout.column, code, "コードの構成に戻せる")
  }

  func testOtherNumbersStayWhenLinesAreAddedAbove() throws {
    let opened = try open(rows(20), size: size)
    let surface = opened.surface
    surface.setPresentation(
      inline,
      rows:
        SurfaceRows(spans: [
          LineSpan(line: 0, otherNumber: 1), LineSpan(line: 5, style: 0, otherNumber: 40),
        ]))
    let text = opened.document.text
    surface.selectedRange = NSRange(location: text.lineStart(2), length: 0)
    surface.placed.view.insertText("new\n")
    XCTAssertEqual(surface.rows.spans.map(\.line), [0, 6])
    XCTAssertEqual(surface.rows.otherNumber(ofLine: 6), 40, "旧番号は変わらない")
    XCTAssertEqual(surface.rows.style(ofLine: 6), 0)
    XCTAssertNil(surface.rows.style(ofLine: 5))
  }

  func testThePresentationSetsTheNumberColumnSize() throws {
    let opened = try open(rows(20), size: size)
    let surface = opened.surface
    var presentation = inline
    presentation.numberWidth = 30
    presentation.numberTrailing = 4
    surface.setPresentation(
      presentation, rows: SurfaceRows(spans: [LineSpan(line: 0, otherNumber: 1)]))
    let config = surface.config
    let own = max(30, ceil(config.numberWidth(21)) + 4)
    XCTAssertEqual(surface.surfaceLayout.gutter.own, own)
    XCTAssertEqual(surface.surfaceLayout.gutter.trailing, 4)
    XCTAssertEqual(surface.surfaceLayout.column, own * 2 + 18)
  }

  func testLineStylesPaintTheWholeRowAndInsertedLinesDrawTheSource() throws {
    let lines = (0..<20).map { "let v\($0) = \($0)" }.joined(separator: "\n") + "\n"
    let opened = try open(lines, size: size)
    let surface = opened.surface
    surface.setPresentation(inline, rows: SurfaceRows())
    let source = InsertedText()
    let removed = source.lines(["first", "let gone = 1"], style: 0)
    _ = source.setRole(.keyword, line: 1)
    surface.setRows(
      SurfaceRows(
        insertions: [RowInsertion(line: 4, content: .lines([removed[1], InsertedLine(style: 0)]))],
        spans: [LineSpan(line: 0, otherNumber: 1), LineSpan(line: 2, style: 0), LineSpan(line: 3)],
        sources: [source]))
    let shot = try pixelShot(opened)
    let config = surface.config
    let layout = surface.surfaceLayout
    func middle(_ item: Double) -> CGFloat {
      config.topInset + CGFloat(item + 0.5) * config.lineHeight
    }
    func inked(_ x: ClosedRange<CGFloat>, _ y: CGFloat, _ test: ([Int]) -> Bool) -> Bool {
      stride(from: x.lowerBound, to: x.upperBound, by: 0.5).contains { test(shot.rgb($0, y)) }
    }
    let isRed = { (rgb: [Int]) in abs(rgb[0] - 128) <= 2 && rgb[1] < 4 && rgb[2] < 4 }
    let text = (layout.text.minX + 1)...(layout.text.minX + 60)
    let sign = (layout.column - 18)...layout.column
    for row in [2.0, 4.0, 5.0] {
      XCTAssertTrue(isRed(shot.rgb(0.5, middle(row))), "表示の行 \(row) の地は列の左端から")
      XCTAssertTrue(isRed(shot.rgb(size.width - 1, middle(row))), "面の右端（スクロールバーの列の下）まで")
      XCTAssertTrue(inked(sign, middle(row)) { $0[2] > 150 }, "記号の列に記号")
    }
    XCTAssertTrue(inked(text, middle(2), isKeyword), "型のある文書の行の字は構文の色")
    XCTAssertTrue(inked(text, middle(4), isKeyword), "差し込んだ行は出どころの行の字を出どころの役割の色で")
    XCTAssertFalse(inked(text, middle(5)) { $0[1] > 60 }, "詰め物に字は無い")
    for row in [1.0, 6.0] {
      XCTAssertFalse(isRed(shot.rgb(0.5, middle(row))), "型の無い行に地は無い")
      XCTAssertTrue(inked(text, middle(row), isKeyword), "型の無い行も構文の色")
      XCTAssertFalse(inked(sign, middle(row)) { $0[2] > 150 }, "型の無い行に記号は無い")
    }
    let split = layout.gutter.other ?? 0
    let number = { (rgb: [Int]) in rgb[1] > 60 }
    let gutter = split...(layout.column - 18)
    XCTAssertTrue(inked(0...split, middle(4), number), "差し込んだ行の左の列に出どころの行の番号")
    XCTAssertFalse(inked(gutter, middle(4), number), "差し込んだ行の右の列は空")
    XCTAssertFalse(inked(0...layout.column - 18, middle(5), number), "詰め物に番号は無い")
    XCTAssertTrue(inked(gutter, middle(6), number), "文書の行の右の列に行の番号")
    XCTAssertTrue(inked(0...split, middle(0), number), "区間のもう一方の番号")
    XCTAssertFalse(inked(0...split, middle(3), number), "もう一方の番号の無い区間は空")
    XCTAssertEqual(layout.gutter.other, max(config.gutterWidth, ceil(config.numberWidth(21)) + 16))
  }

  func testAWrappedStyledLineShowsItsGroundOnEverySegmentAndItsGearOnTheFirst() throws {
    let words = (0..<60).map { "w\($0)" }.joined(separator: " ")
    let opened = try open("\(words)\nshort\n", name: "a.txt", size: size)
    let surface = opened.surface
    surface.setPresentation(
      inline,
      rows: SurfaceRows(spans: [LineSpan(line: 0, style: 0, otherNumber: 7), LineSpan(line: 1)]))
    let wrap = try XCTUnwrap(surface.rows.wrap(ofLine: 0), "前提: 行 0 は折り返す")
    XCTAssertGreaterThanOrEqual(wrap.segments, 2)
    let shot = try pixelShot(opened)
    let config = surface.config
    let layout = surface.surfaceLayout
    let middle = { (segment: Int) in config.topInset + (CGFloat(segment) + 0.5) * config.lineHeight
    }
    func inked(_ x: ClosedRange<CGFloat>, _ y: CGFloat, _ test: ([Int]) -> Bool) -> Bool {
      stride(from: x.lowerBound, to: x.upperBound, by: 0.5).contains { test(shot.rgb($0, y)) }
    }
    let isRed = { (rgb: [Int]) in abs(rgb[0] - 128) <= 2 && rgb[1] < 4 && rgb[2] < 4 }
    let sign = (layout.column - 18)...layout.column
    let numbers = 0...(layout.column - 18)
    let number = { (rgb: [Int]) in rgb[1] > 60 }
    for segment in 0..<wrap.segments {
      XCTAssertTrue(isRed(shot.rgb(0.5, middle(segment))), "段 \(segment) に地")
      XCTAssertEqual(inked(sign, middle(segment)) { $0[2] > 150 }, segment == 0, "段 \(segment) の記号")
      XCTAssertEqual(inked(numbers, middle(segment), number), segment == 0, "段 \(segment) の番号")
    }
    XCTAssertFalse(isRed(shot.rgb(0.5, middle(wrap.segments))), "前提: 型の無い次の行に地は無い")
  }

  func testAFaceThatDoesNotNumberItsOwnLinesStillNumbersTheInsertedLines() throws {
    let opened = try open("", size: size)
    let surface = opened.surface
    let source = InsertedText()
    let removed = source.lines(["let gone = 1"], style: 0)
    var presentation = inline
    presentation.numbersOwnLines = false
    let rows = SurfaceRows(
      insertions: [RowInsertion(line: 0, content: .lines(removed))], sources: [source])
    surface.setPresentation(presentation, rows: rows)
    let config = surface.config
    let layout = surface.surfaceLayout
    let split = layout.gutter.other ?? 0
    let number = { (rgb: [Int]) in rgb[1] > 60 }
    func inked(_ shot: PixelShot, _ x: ClosedRange<CGFloat>, row: Double) -> Bool {
      let y = config.topInset + CGFloat(row + 0.5) * config.lineHeight
      return stride(from: x.lowerBound, to: x.upperBound, by: 0.5).contains {
        number(shot.rgb($0, y))
      }
    }
    let own = split...(layout.column - 18)
    let shot = try pixelShot(opened)
    XCTAssertTrue(inked(shot, 0...split, row: 0), "差し込んだ行の左の列に出どころの番号")
    XCTAssertFalse(inked(shot, own, row: 1), "文書の行に番号は無い")
    surface.setPresentation(inline, rows: rows)
    XCTAssertTrue(inked(try pixelShot(opened), own, row: 1), "前提: 描く面なら文書の行に番号")
  }

  func testInsertedLinesShowWhitespaceDots() throws {
    let opened = try open(rows(20), size: size)
    let surface = opened.surface
    surface.setPresentation(inline, rows: SurfaceRows())
    let source = InsertedText()
    let lines = source.lines(["a    b"])
    surface.setRows(
      SurfaceRows(insertions: [RowInsertion(line: 2, content: .lines(lines))], sources: [source]))
    let shot = try pixelShot(opened)
    let config = surface.config
    let left = surface.surfaceLayout.text.minX
    let y = config.topInset + 2.5 * config.lineHeight
    let isDot = { (rgb: [Int]) in rgb.allSatisfy { (96...160).contains($0) } }
    XCTAssertTrue(
      stride(from: left + config.cell, to: left + config.cell * 5, by: 0.5).contains {
        isDot(shot.rgb($0, y))
      }, "差し込んだ行の空白の点")
  }

  func testSourceRolesRedrawTheInsertedLines() throws {
    let opened = try open(rows(20), size: size)
    let surface = opened.surface
    surface.setPresentation(inline, rows: SurfaceRows())
    let source = InsertedText()
    let lines = source.lines(["let gone = 1"])
    surface.setRows(
      SurfaceRows(insertions: [RowInsertion(line: 2, content: .lines(lines))], sources: [source]))
    let config = surface.config
    let layout = surface.surfaceLayout
    let y = config.topInset + 2.5 * config.lineHeight
    func keyword(_ shot: PixelShot) -> Bool {
      stride(from: layout.text.minX + 1, to: layout.text.minX + 60, by: 0.5).contains {
        isKeyword(shot.rgb($0, y))
      }
    }
    XCTAssertFalse(keyword(try pixelShot(opened)), "前提: 役割の無い字は本文の色")
    let changed = source.setRole(.keyword, line: 0)
    XCTAssertFalse(keyword(try pixelShot(opened)), "知らせるまでは引いた写しの色")
    surface.rowSourceRolesDidChange(changed)
    XCTAssertTrue(keyword(try pixelShot(opened)), "知らせを受けて出どころの写しを引き直す")
  }

  func testReplacingTheSourceRedrawsTheInsertedLines() throws {
    let opened = try open(rows(20), size: size)
    let surface = opened.surface
    surface.setPresentation(inline, rows: SurfaceRows())
    let colored = InsertedText()
    let lines = colored.lines(["let gone = 1"])
    _ = colored.setRole(.keyword, line: 0)
    let plain = InsertedText()
    _ = plain.lines(["let gone = 1"])
    let insertions = [RowInsertion(line: 2, content: .lines(lines))]
    surface.setRows(SurfaceRows(insertions: insertions, sources: [colored]))
    let config = surface.config
    let layout = surface.surfaceLayout
    let y = config.topInset + 2.5 * config.lineHeight
    func keyword(_ shot: PixelShot) -> Bool {
      stride(from: layout.text.minX + 1, to: layout.text.minX + 60, by: 0.5).contains {
        isKeyword(shot.rgb($0, y))
      }
    }
    XCTAssertTrue(keyword(try pixelShot(opened)), "前提: 前の出どころの役割の色")
    surface.setRows(SurfaceRows(insertions: insertions, sources: [plain]))
    XCTAssertFalse(keyword(try pixelShot(opened)), "新しい出どころの写しで描く")
  }

  func testClickingTheNumbersOfAnInsertedLineSelectsNothing() throws {
    let opened = try hosted(rows(20), size: size)
    let surface = opened.surface
    surface.setPresentation(inline, rows: SurfaceRows())
    let source = InsertedText()
    surface.setRows(
      SurfaceRows(
        insertions: [
          RowInsertion(line: 3, content: .lines(source.lines(["gone"])))
        ], sources: [source]))
    surface.selectedRange = NSRange(location: 1, length: 0)
    let config = surface.config
    let at = CGPoint(x: 4, y: config.topInset + 3.5 * config.lineHeight)
    try mouse(opened, .leftMouseDown, at: at)
    try mouse(opened, .leftMouseUp, at: at)
    XCTAssertEqual(surface.selectedRange, NSRange(location: 1, length: 0))
    let line = CGPoint(x: 4, y: config.topInset + 4.5 * config.lineHeight)
    try mouse(opened, .leftMouseDown, at: line)
    try mouse(opened, .leftMouseUp, at: line)
    let text = opened.document.text
    XCTAssertEqual(
      surface.selectedRange,
      NSRange(location: text.lineStart(3), length: text.lineStart(4) - text.lineStart(3)),
      "文書の行の番号は行を選ぶ")
  }

  func testChangingTheColumnsAsksZonesAgain() throws {
    let opened = try open(rows(20), size: size)
    let surface = opened.surface
    let zone = BoxZone(height: 40)
    let rows = SurfaceRows(insertions: [RowInsertion(line: 3, content: .zone(zone))])
    surface.setPresentation(SurfacePresentation(showsMinimap: false), rows: rows)
    surface.setPresentation(inline, rows: rows)
    XCTAssertEqual(zone.widths.last, surface.surfaceLayout.text.width)
    XCTAssertLessThan(zone.widths.last ?? 0, zone.widths.first ?? 0)
  }

  func testAZonePlacedAfterAWidthChangeWithoutZonesIsAskedAtTheFinalWidth() throws {
    let opened = try open(rows(20), size: size)
    let surface = opened.surface
    surface.setPresentation(inline, rows: SurfaceRows())
    let zone = BoxZone(height: 40)
    let short = [LineSpan(line: 0, otherNumber: 1)]
    let long = [LineSpan(line: 0, otherNumber: 123_456)]
    let placed = SurfaceRows(
      insertions: [RowInsertion(line: 3, content: .zone(zone))], spans: short)
    surface.setRows(placed)
    surface.setRows(SurfaceRows(spans: short))
    surface.setRows(SurfaceRows(spans: long))
    XCTAssertLessThan(surface.surfaceLayout.text.width, zone.widths[0], "前提: 差し込みの無い間に幅が狭まった")
    surface.setRows(placed)
    XCTAssertEqual(zone.widths.last, surface.surfaceLayout.text.width)
  }

  func testRegrowingAZoneKeepsTheLineSpans() throws {
    let opened = try open(rows(20), size: size)
    let surface = opened.surface
    surface.setPresentation(inline, rows: SurfaceRows())
    let zone = BoxZone(height: 40)
    let spans = [LineSpan(line: 0, otherNumber: 123_456), LineSpan(line: 2, style: 0)]
    surface.setRows(
      SurfaceRows(insertions: [RowInsertion(line: 3, content: .zone(zone))], spans: spans))
    let column = surface.surfaceLayout.column
    zone.height = 80
    surface.redrawZone(zone)
    XCTAssertEqual(surface.rows.heights, [80], "前提: 並びが組み直された")
    XCTAssertEqual(surface.rows.spans, spans)
    XCTAssertEqual(surface.surfaceLayout.column, column, "番号の列は縮まない")
    let shot = try pixelShot(opened)
    let rgb = shot.rgb(0.5, surface.config.topInset + 2.5 * surface.config.lineHeight)
    XCTAssertTrue(abs(rgb[0] - 128) <= 2 && rgb[1] < 4 && rgb[2] < 4, "行の地が残る")
  }
}
