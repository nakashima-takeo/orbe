import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

/// 1 行の、文書の列と描く位置の対応。正解は、描く字の列を 1 字ずつ並べた素朴な列（本文の何文字目か、どの差し込みの何文字目か）
/// から数える。壊れると、差し込みのある行で、キャレット・選択・当たりが隣の字にずれるか、↑↓ が同じ段から進まない。
final class ShownMapTests: XCTestCase {
  /// 描く字 1 つ——本文の `column` 文字目か、列 `column` の差し込みの `inserted` 文字目。
  private struct Shown: Equatable {
    var column: Int
    var inserted: Int?
  }

  private struct Sample {
    let map: ShownMap
    /// 描く字の列。
    let line: [Shown]
    /// 本文の字の数。
    let length: Int

    /// 列 `column` の前の描く位置（差し込みの前と後ろ）。
    func places(of column: Int) -> ClosedRange<Int> {
      let before = line.firstIndex { $0.column >= column } ?? line.count
      let after = line.firstIndex { $0.column >= column && $0.inserted == nil } ?? line.count
      return before...after
    }
  }

  private func sample(_ generator: inout SplitMix) -> Sample {
    let length = Int.random(in: 0...12, using: &generator)
    var spans: [InsertedCharacters.Span] = []
    var line: [Shown] = []
    var text = 0
    for column in 0...length {
      if Int.random(in: 0..<3, using: &generator) == 0 {
        let count = Int.random(in: 0...4, using: &generator)
        spans.append(
          InsertedCharacters.Span(columns: column..<column, text: text..<text + count, style: 0))
        text += count
        line += (0..<count).map { Shown(column: column, inserted: $0) }
      }
      if column < length { line.append(Shown(column: column)) }
    }
    return Sample(map: ShownMap(spans[...]), line: line, length: length)
  }

  /// 描く字の列 `count` 文字を乱数で分けた段。
  private func segments(_ count: Int, _ generator: inout SplitMix) -> [SegmentRange] {
    let starts = count < 2 ? [] : (1..<count).filter { _ in Bool.random(using: &generator) }
    let wrap = WrappedLine(
      starts: starts.map { ShownOffset($0) }, indent: 0, ends: starts.map { ShownOffset($0) })
    return (0..<wrap.segments).map { SegmentRange($0, of: starts.isEmpty ? nil : wrap) }
  }

  func testPositionsMatchTheLineCountedCharacterByCharacter() {
    var generator = SplitMix(seed: 0x51)
    for index in 0..<400 {
      let sample = sample(&generator)
      let (map, line) = (sample.map, sample.line)
      for column in 0...sample.length {
        let places = sample.places(of: column)
        XCTAssertEqual(map.shown(ofColumn: column).index, places.upperBound, "\(index): 後ろ")
        XCTAssertEqual(
          map.shown(ofColumn: column, upstream: true).index, places.lowerBound, "\(index): 前")
      }
      for offset in 0...line.count {
        let position = ShownOffset(offset)
        XCTAssertEqual(
          map.column(at: position), line[..<offset].filter { $0.inserted == nil }.count,
          "\(index): 列")
        let target = map.target(at: position)
        XCTAssertEqual(map.shown(of: target), position, "\(index): 指す字へ戻る")
        if offset < line.count {
          XCTAssertEqual(target.column, line[offset].column, "\(index): 指す字の列")
          XCTAssertEqual(target.inserted, line[offset].inserted, "\(index): 差し込みの中の番号")
        }
      }
    }
  }

  /// 列の区間の字は、段ごとに、差し込んだ字を除いた所にちょうど描かれる。
  func testColumnRangesCoverOnlyTheirOwnCharacters() {
    var generator = SplitMix(seed: 0x52)
    for index in 0..<400 {
      let sample = sample(&generator)
      let lower = Int.random(in: 0...sample.length, using: &generator)
      let columns = lower..<Int.random(in: lower...sample.length, using: &generator)
      for segment in segments(sample.line.count, &generator) {
        let end = segment.end?.index ?? sample.line.count
        let expected = (segment.start.index..<end).filter {
          sample.line[$0].inserted == nil && columns.contains(sample.line[$0].column)
        }
        let pieces = sample.map.shown(ofColumns: columns, in: segment)
        XCTAssertEqual(
          pieces.flatMap { $0.absolute(from: segment.start).map(\.index) }, expected,
          "\(index): \(columns)")
        XCTAssertTrue(pieces.allSatisfy { !$0.isEmpty }, "\(index): 空の区間を返さない")
      }
    }
  }

  /// 段の中の描く位置から求めたキャレットは、本文の字のある段では必ずその段に描かれ、本文の字の境なら、その位置のまま。
  func testCaretsStayInTheSegmentTheyWereAskedFor() {
    var generator = SplitMix(seed: 0x53)
    for index in 0..<400 {
      let sample = sample(&generator)
      let line = sample.line
      for segment in segments(line.count, &generator) {
        let end = segment.end?.index ?? line.count
        let hasText = line[segment.start.index..<end].contains { $0.inserted == nil }
        for offset in segment.start.index...end {
          let position = ShownOffset(offset)
          let caret = sample.map.caret(at: position, in: segment)
          let shown = sample.map.shown(ofColumn: caret.column, upstream: caret.upstream)
          let label = "\(index): \(segment) の \(offset)"
          if hasText {
            XCTAssertTrue(segment.holds(shown, upstream: caret.upstream), label)
          }
          if sample.map.insertion(at: position) == nil { XCTAssertEqual(shown, position, label) }
        }
      }
    }
  }

  /// 差し込みの前と後ろの両方が段の中にあれば、近い方に立つ。段の端に掛かる差し込みでは、段の中に描かれる側だけに立つ。
  func testCaretsTakeTheReachableSideOfAnInsertion() {
    let map = ShownMap([InsertedCharacters.Span(columns: 4..<6, text: 0..<4, style: 0)])
    struct Case {
      let name: String
      let start: ShownOffset
      let end: ShownOffset?
      let isBefore: [Bool]
    }
    let cases = [
      Case(name: "段の途中に収まる", start: 2, end: 10, isBefore: [true, true, true, false, false]),
      Case(
        name: "段の頭から始まり、途中で終わる", start: 4, end: 10,
        isBefore: [false, false, false, false, false]),
      Case(
        name: "途中から始まり、段の終わりで終わる", start: 2, end: 8,
        isBefore: [true, true, true, true, true]),
      Case(
        name: "行の最後の段の終わりで終わる", start: 4, end: nil,
        isBefore: [false, false, false, false, false]),
      Case(
        name: "段の全部を占める", start: 4, end: 8, isBefore: [true, true, true, false, false]),
    ]
    for sample in cases {
      var segment = SegmentRange.whole
      (segment.start, segment.end) = (sample.start, sample.end)
      let carets = (4...8).map { map.caret(at: $0, in: segment) }
      XCTAssertEqual(carets.map(\.column), [4, 4, 4, 4, 4], sample.name)
      XCTAssertEqual(carets.map(\.upstream), sample.isBefore, sample.name)
    }
    let wrap = WrappedLine(starts: [6], indent: 0, ends: [6])
    XCTAssertTrue(
      map.caret(at: 6, in: SegmentRange(0, of: wrap)).upstream, "段の途中から始まり、次の段へ続く")
    XCTAssertFalse(
      map.caret(at: 6, in: SegmentRange(1, of: wrap)).upstream, "前の段から続き、段の途中で終わる")
  }
}
