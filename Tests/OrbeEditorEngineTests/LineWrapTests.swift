import CoreText
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

final class LineWrapTests: XCTestCase {
  private let font = CTFontCreateUIFontForLanguage(.userFixedPitch, 12, nil)!

  private var cell: CGFloat {
    LineShaper.shape(" ", font: font).width
  }

  private func metrics(columns: Double, tab: Int = 4) -> LineWrap.Metrics {
    LineWrap.Metrics(
      font: font, width: CGFloat(columns) * cell, tabWidth: CGFloat(tab) * cell
    ) { _ in 0 }
  }

  private func segments(_ line: String, _ metrics: LineWrap.Metrics) -> [String] {
    let shown = LineShaper.display(LineShaper.source(line))
    guard let wrap = LineWrap.wrap(shown, metrics) else { return [line] }
    let units = Array(line.utf16)
    return (0..<wrap.segments).map { segment in
      let range = SegmentRange(segment, of: wrap).units(in: shown)
      return String(
        decoding: units[range.lowerBound.index..<range.upperBound.index], as: UTF16.self)
    }
  }

  func testFittingLinesStayOnOneSegment() {
    XCTAssertNil(
      LineWrap.wrap(LineShaper.display(LineShaper.source("short")), metrics(columns: 10)))
    XCTAssertNil(
      LineWrap.wrap(LineShaper.display(LineShaper.source("あいうえお")), metrics(columns: 10)))
  }

  func testBreaksAfterSpaces() {
    XCTAssertEqual(segments("hello world again", metrics(columns: 12)), ["hello world ", "again"])
    XCTAssertEqual(segments("aaaa bbbb cccc", metrics(columns: 7)), ["aaaa ", "bbbb ", "cccc"])
  }

  func testLongWordsBreakAtGraphemes() {
    XCTAssertEqual(segments("abcdefghij", metrics(columns: 4)), ["abcd", "efgh", "ij"])
    XCTAssertEqual(segments("abc", metrics(columns: 0.5)), ["a", "b", "c"])
    XCTAssertEqual(segments("👍🏽👍🏽👍🏽", metrics(columns: 3)).joined(), "👍🏽👍🏽👍🏽")
  }

  func testJapaneseKinsoku() {
    let narrow = metrics(columns: 6)
    for line in ["あいうえ。おかき", "あいうえっおかき", "あいうえーおかき", "あいう「えお」かき"] {
      for segment in segments(line, narrow).dropFirst() {
        XCTAssertFalse(
          "。、」）っーァ".contains(segment.first!), "\(line) の段 \(segment) の頭")
      }
      for segment in segments(line, narrow).dropLast() {
        XCTAssertFalse("「（".contains(segment.last!), "\(line) の段 \(segment) の終わり")
      }
      XCTAssertEqual(segments(line, narrow).joined(), line)
    }
  }

  func testContinuationIndent() {
    let shown = LineShaper.display(LineShaper.source("    aaa bbb ccc ddd"))
    let wrap = LineWrap.wrap(shown, metrics(columns: 12))
    XCTAssertEqual(wrap.map { CGFloat($0.indent) }, 4 * cell)
    let deep = LineWrap.wrap(
      LineShaper.display(LineShaper.source("        aaa bbb")), metrics(columns: 12))
    XCTAssertEqual(deep?.indent, 0)
  }

  func testResumingMatchesWrappingFromTheStart() {
    let pieces = [
      "word ", "語", "、", "（", "）", "\t", "e\u{301}", "😀", "👩‍💻", "  ", "x", "longidentifier", "。",
      "\u{202E}", "\u{200E}", "\u{FFFC}",
    ]
    var generator = SplitMix(seed: 11)
    for columns in [13.0, 40] {
      let metrics = metrics(columns: columns)
      for _ in 0..<400 {
        var line = (0..<Int.random(in: 1...60, using: &generator)).map { _ in
          pieces.randomElement(using: &generator)!
        }.joined()
        let units = Array(line.utf16)
        let at = Int.random(in: 0...units.count, using: &generator)
        let removed = Int.random(in: 0...min(3, units.count - at), using: &generator)
        let inserted = Array(pieces.randomElement(using: &generator)!.utf16)
        let shownBefore = LineShaper.display(LineShaper.source(line))
        line = String(decoding: units[..<at] + inserted + units[(at + removed)...], as: UTF16.self)
        guard let old = LineWrap.wrap(shownBefore, metrics) else { continue }
        let shown = LineShaper.display(LineShaper.source(line))
        XCTAssertEqual(
          LineWrap.wrap(
            shown, metrics, resuming: LineWrap.Resume(old: old, edited: ShownOffset(at))),
          LineWrap.wrap(shown, metrics), "\(columns) 桁: \(line)")
      }
    }
    let cell = cell
    for columns in [40.0, 41] {
      let marked = LineWrap.Metrics(
        font: font, width: CGFloat(columns) * cell, tabWidth: 4 * cell
      ) { CGFloat(String($0).count + 1) * cell }
      for (omitted, edit) in [(50, "abc"), (1_000, ""), (99, "xx")] {
        let long = String(repeating: "x", count: LineShaper.limit + omitted)
        let old = LineWrap.wrap(LineShaper.display(LineShaper.source(long)), marked)!
        let at = LineShaper.limit + omitted / 2
        var units = Array(long.utf16)
        units.replaceSubrange(at..<at + 1, with: Array(edit.utf16))
        let shown = LineShaper.display(LineShaper.source(String(decoding: units, as: UTF16.self)))
        XCTAssertEqual(
          LineWrap.wrap(
            shown, marked, resuming: LineWrap.Resume(old: old, edited: ShownOffset(at))),
          LineWrap.wrap(shown, marked), "\(columns) 桁・打ち切った \(omitted) 単位の中を編集する")
      }
    }
  }

  func testShapedSegmentsFitTheWidth() {
    let lines = [
      String(repeating: "日本語の文と English words が混ざる行。", count: 6),
      String(repeating: "※記号★と◐、全角の（括弧）と ① を含む。", count: 6),
      String(repeating: "\tタブ\tを\t含む\t行 ", count: 8),
      String(repeating: "longidentifier_", count: 20),
      String(repeating: "abc\u{202E}def\u{200E} ", count: 12),
      String(repeating: "abc\u{202E}def\u{FFFC}\u{200E} ", count: 12),
    ]
    for columns in [17.0, 40, 63.5] {
      let metrics = metrics(columns: columns)
      for line in lines {
        let shown = LineShaper.display(LineShaper.source(line))
        guard let wrap = LineWrap.wrap(shown, metrics) else {
          XCTFail("\(columns) 桁で折り返す")
          continue
        }
        for segment in 0..<wrap.segments {
          let range = SegmentRange(segment, of: wrap).units(in: shown)
          XCTAssertFalse(range.isEmpty, "どの段にも字がある")
          let piece = shown.segment(range, last: segment + 1 == wrap.segments)
          let width =
            LineShaper.shape(piece, font: font, tabWidth: metrics.tabWidth).width
            + (segment > 0 ? CGFloat(wrap.indent) : 0)
          XCTAssertLessThanOrEqual(width, metrics.width + 0.01, "\(columns) 桁の段 \(segment)")
        }
      }
    }
  }
}
