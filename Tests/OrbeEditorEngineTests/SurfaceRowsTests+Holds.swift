import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

/// 並びを置き直すかの判定と並びの契約。壊れると、表示の構成だけを置き直す打鍵のたびに縦の並びを作り直す、中身の違う並びを
/// 置き直さずに古い差し込みを描き続ける、契約に背く並びを置いて行 ↔ y の式が壊れる。
extension SurfaceRowsTests {
  /// 中身が今と同じ並びを置いても、並びを作り直さない。区間・差し込み・畳み・出どころのどれかが違えば作り直す。
  func testPlacingRowsRebuildsOnlyWhenTheContentDiffers() throws {
    let opened = try openRows(40)
    let surface = opened.surface
    let presentation = SurfacePresentation(
      showsMinimap: false,
      rowBands: [
        RowBand(height: 20, background: .darkGray), RowBand(height: 10, background: .gray),
      ])
    let source = InsertedText()
    let lines = source.lines(["a", "b", "c", "d"])
    let otherSource = InsertedText()
    _ = otherSource.lines(["a", "b", "c", "d"])
    let zone = BoxZone(height: 30)
    let partnerZone = BoxZone(height: 30)
    let base = SurfaceRows(
      insertions: [
        RowInsertion(line: 2, content: .lines(Array(lines[0..<2]))),
        RowInsertion(line: 5, content: .zone(zone)),
        RowInsertion(line: 8, content: .gap(partnerZone)),
        RowInsertion(line: 10, content: .rowBand(0)),
        RowInsertion(line: 12, content: .lines(Array(lines[2..<4]))),
      ],
      spans: [
        LineSpan(line: 0, style: 1), LineSpan(line: 4, otherNumber: 3),
        LineSpan(line: 20, markGroup: 0),
      ],
      sources: [source], folds: [14..<16, 18..<19])
    surface.setPresentation(presentation, rows: base)
    let placed = surface.rows.version
    surface.setPresentation(presentation, rows: base)
    XCTAssertEqual(surface.rows.version, placed, "同じ中身なら作り直さない")

    let variants = Self.variants(
      lines: lines, zone: zone, partnerZone: partnerZone, otherSource: otherSource)
    for (label, change) in variants {
      var changed = base
      change(&changed)
      surface.setPresentation(presentation, rows: base)
      let before = surface.rows.version
      surface.setPresentation(presentation, rows: changed)
      XCTAssertGreaterThan(surface.rows.version, before, label)
      let again = surface.rows.version
      surface.setPresentation(presentation, rows: changed)
      XCTAssertEqual(surface.rows.version, again, "\(label): 置いた並びと同じ中身なら作り直さない")
    }
    withExtendedLifetime(opened) {}
  }

  /// 見本の並び（→ `testPlacingRowsRebuildsOnlyWhenTheContentDiffers`）を 1 か所ずつ変える書き換えと、その名前。
  private static func variants(
    lines: [InsertedLine], zone: BoxZone, partnerZone: BoxZone, otherSource: InsertedText
  ) -> [(String, (inout SurfaceRows) -> Void)] {
    [
      ("出どころ", { $0.sources = [otherSource] }),
      ("区間の数", { $0.spans.removeLast() }),
      ("末尾の区間の始まり", { $0.spans[2].line = 21 }),
      ("途中の区間の始まり", { $0.spans[1].line = 5 }),
      ("途中の区間のもう一方の番号", { $0.spans[1].otherNumber = 4 }),
      (
        "途中の区間の操作ガター",
        { $0.spans[1].gutterButtons = GutterButtons(leading: GutterButton(id: 1, style: 0)) }
      ),
      ("差し込みの数", { $0.insertions.removeLast() }),
      ("差し込みの境", { $0.insertions[1].line = 6 }),
      ("差し込みの種類", { $0.insertions[3].content = .gap(partnerZone) }),
      ("差し込んだ行の数", { $0.insertions[0].content = .lines([lines[0]]) }),
      (
        "差し込んだ行の中身",
        { $0.insertions[4].content = .lines([lines[2], InsertedLine(line: 3, style: 2)]) }
      ),
      ("絵の差し込みの同一性", { $0.insertions[1].content = .zone(BoxZone(height: 30)) }),
      ("空きの同一性", { $0.insertions[2].content = .gap(zone) }),
      ("飾り帯の番号", { $0.insertions[3].content = .rowBand(1) }),
      ("畳みの数", { $0.folds.removeLast() }),
      ("畳みの範囲", { $0.folds[1] = 18..<20 }),
    ]
  }

  /// 並びの契約を守る並びの検査は、絵の差し込みの絵を返す（空きが指す絵は返さない）。
  func testTheRowsContractReturnsTheZonesButNotTheGaps() throws {
    let first = BoxZone(height: 10)
    let second = BoxZone(height: 10)
    let partner = BoxZone(height: 10)
    let valid = SurfaceRows(
      insertions: [
        RowInsertion(line: 0, content: .lines([InsertedLine(line: 2), InsertedLine()])),
        RowInsertion(line: 0, content: .zone(first)),
        RowInsertion(line: 4, content: .gap(partner)),
        RowInsertion(line: 4, content: .gap(first)),
        RowInsertion(line: 7, content: .rowBand(0)),
        RowInsertion(line: 10, content: .zone(second)),
      ],
      spans: [LineSpan(line: 0), LineSpan(line: 9)], folds: [2..<4, 4..<5])
    XCTAssertEqual(
      Set(try Self.contractZones(valid).map(ObjectIdentifier.init)),
      Set([first, second].map(ObjectIdentifier.init)))
    XCTAssertEqual(try Self.contractZones(SurfaceRows()).count, 0)
  }

  /// 並びの契約の検査は、背いたところを名指しする。
  func testTheRowsContractNamesEachViolation() {
    let zone = BoxZone(height: 10)
    let cases: [(RowsViolation, SurfaceRows)] = [
      (
        .boundaries,
        SurfaceRows(insertions: [
          RowInsertion(line: 5, content: .rowBand(0)), RowInsertion(line: 3, content: .rowBand(0)),
        ])
      ),
      (.boundaries, SurfaceRows(insertions: [RowInsertion(line: 11, content: .rowBand(0))])),
      (.spans, SurfaceRows(spans: [LineSpan(line: 3), LineSpan(line: 3)])),
      (.spans, SurfaceRows(spans: [LineSpan(line: 10)])),
      (.folds, SurfaceRows(folds: [3..<3])),
      (.folds, SurfaceRows(folds: [2..<5, 4..<6])),
      (.folds, SurfaceRows(folds: [8..<11])),
      (
        .insertedLines,
        SurfaceRows(insertions: [RowInsertion(line: 0, content: .lines([InsertedLine(line: 3)]))])
      ),
      (
        .insertedLines,
        SurfaceRows(insertions: [
          RowInsertion(line: 0, content: .lines([InsertedLine(line: 0, source: 1)]))
        ])
      ),
      (.rowBands, SurfaceRows(insertions: [RowInsertion(line: 0, content: .rowBand(1))])),
      (
        .repeatedZone,
        SurfaceRows(insertions: [
          RowInsertion(line: 0, content: .zone(zone)),
          RowInsertion(line: 5, content: .zone(zone)),
        ])
      ),
      (.characterRows, Self.marking([(3, [0..<1]), (3, [2..<3])])),
      (.characterRows, Self.marking([(10, [0..<1])])),
      (.characterRows, Self.marking([], source: [(3, [0..<1])])),
      (.characterColumns, Self.marking([(3, [0..<2, 1..<3])])),
      (.characterStyles, Self.marking([(3, [0..<1])], style: 1)),
    ]
    for (expected, rows) in cases {
      XCTAssertEqual(Self.contractViolation(rows), expected, "\(expected)")
    }
  }

  /// 字の範囲だけを持つ並び——文書の行の字の範囲 `document` と、出どころの行の字の範囲 `source`。
  private static func marking(
    _ document: [(line: Int, columns: [Range<Int>])],
    source: [(line: Int, columns: [Range<Int>])] = [], style: Int = 0
  ) -> SurfaceRows {
    let ranges = { (lines: [(line: Int, columns: [Range<Int>])]) in
      lines.reduce(into: SurfaceCharacters.Rows()) { rows, entry in
        rows.append(
          SurfaceCharacters.Row(line: entry.line),
          entry.columns.map { SurfaceCharacters.Span(columns: $0, style: style) })
      }
    }
    return SurfaceRows(
      characters: SurfaceCharacters(document: ranges(document), sources: [ranges(source)]))
  }

  /// 行数 10・出どころ 1 つ（3 行）・飾り帯 1 つの面に置く並び `rows` の、契約の検査の結果。
  private static func contractZones(_ rows: SurfaceRows) throws(RowsViolation) -> [SurfaceZone] {
    try MetalTextSurface.zones(validating: rows, lineCount: 10, sourceLines: [3], rowBands: 1)
  }

  /// 字の範囲も検査する（字の範囲の見え方は 1 つとする）。
  private static func contractViolation(_ rows: SurfaceRows) -> RowsViolation? {
    do {
      _ = try contractZones(rows)
      try MetalTextSurface.validate(
        rows.characters, lineCount: 10, sourceLines: [3], styles: 1)
      return nil
    } catch {
      return error
    }
  }

  /// 区間・差し込んだ行・操作ガターのボタンの比べ方は、どの欄が違っても違う（欄を足したら、比べ方とここの書き換えの両方に
  /// 足す）。
  func testSpansAndInsertedLinesDifferWhenAnyFieldDiffers() {
    let buttons = GutterButtons(
      leading: GutterButton(id: 1, style: 0), trailing: GutterButton(id: 2, style: 1))
    let otherButtons: [GutterButtons] = [
      GutterButtons(leading: GutterButton(id: 9, style: 0), trailing: buttons.trailing),
      GutterButtons(leading: GutterButton(id: 1, style: 9), trailing: buttons.trailing),
      GutterButtons(leading: nil, trailing: buttons.trailing),
      GutterButtons(leading: buttons.leading, trailing: GutterButton(id: 2, style: 9)),
    ]
    XCTAssertEqual(Mirror(reflecting: buttons).children.count, 2, "前提: 操作ガターのボタンの欄は左右")
    XCTAssertEqual(
      Mirror(reflecting: GutterButton(id: 1, style: 0)).children.count, 2, "前提: ボタンの欄は id と見た目")
    XCTAssertEqual(buttons, buttons)
    for other in otherButtons { XCTAssertNotEqual(buttons, other) }

    let span = LineSpan(
      line: 3, style: 1, otherNumber: 2, markGroup: 0, override: 1, gutterFill: 0,
      gutterButtons: buttons, numberSelectGroup: 0)
    let spanChanges: [(inout LineSpan) -> Void] = [
      { $0.line = 4 }, { $0.style = nil }, { $0.otherNumber = 5 }, { $0.markGroup = 1 },
      { $0.override = nil }, { $0.gutterFill = 1 }, { $0.gutterButtons = otherButtons[0] },
      { $0.numberSelectGroup = nil },
    ]
    XCTAssertEqual(Mirror(reflecting: span).children.count, spanChanges.count, "前提: 区間の欄ごとに書き換える")
    XCTAssertEqual(span, span)
    for (index, change) in spanChanges.enumerated() {
      var other = span
      change(&other)
      XCTAssertNotEqual(span, other, "区間の欄 \(index)")
    }

    let line = InsertedLine(
      line: 3, source: 1, showsNumber: true, style: 1, markGroup: 0, override: 1, gutterFill: 0,
      gutterButtons: buttons, numberSelectGroup: 0)
    let lineChanges: [(inout InsertedLine) -> Void] = [
      { $0.line = nil }, { $0.source = 0 }, { $0.showsNumber = false }, { $0.style = 2 },
      { $0.markGroup = nil }, { $0.override = 2 }, { $0.gutterFill = nil },
      { $0.gutterButtons = nil }, { $0.numberSelectGroup = 1 },
    ]
    XCTAssertEqual(
      Mirror(reflecting: line).children.count, lineChanges.count, "前提: 差し込んだ行の欄ごとに書き換える")
    XCTAssertEqual(line, line)
    for (index, change) in lineChanges.enumerated() {
      var other = line
      change(&other)
      XCTAssertNotEqual(line, other, "差し込んだ行の欄 \(index)")
    }
  }
}
