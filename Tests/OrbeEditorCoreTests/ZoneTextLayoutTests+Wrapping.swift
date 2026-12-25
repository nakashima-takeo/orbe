import AppKit
import CoreText
import OrbeTestSupport
import XCTest

@testable import OrbeEditorCore

extension ZoneTextLayoutTests {
  func testLinesBreakOnlyWhereTheTextWithoutPaddingBreaks() {
    assertLinesBreak(seeds: Self.lineBreakSeeds.prefix(1), count: 20)
  }

  func testLinesBreakOnlyWhereTheTextWithoutPaddingBreaksAtFullScale() throws {
    try Fuzz.skipFullScaleIfExcluded()
    assertLinesBreak(seeds: Self.lineBreakSeeds, count: 200)
  }

  private static let lineBreakSeeds: [UInt64] = [3]

  private func assertLinesBreak(seeds: some Sequence<UInt64>, count: Int) {
    let fixed: [([String], [Int])] = [
      (["あいうえお", "code", "かきくけこ"], [1]), (["これは", "a", "と", "b", "と", "c", "です。"], [1, 3, 5]),
      (["あいうえお「", "code", "」。かきく"], [1]), (["see the ", "code", " and then more words"], [1]),
      (["aaaa bbbb cccc dddd ", "String", "s are values"], [1]),
      (["several ", "Int", "s and ", "nil", "able values here"], [1, 3]),
      (["use the ", "foo", "-based one"], [1]), (["now re", "build", " it again"], [1]),
    ]
    var cases = fixed.enumerated().map {
      (label: "決まった \($0) 件め", parts: $1.0, codes: $1.1, step: CGFloat(1.5))
    }
    let words = ["see", " ", "the", "-", "あいう", "。", "「", "」", "אבג", "x"]
    for seed in seeds {
      var random = SplitMix(seed: seed)
      for index in 0..<count {
        let parts = (0..<(3 + random.next(8))).map { _ in
          words[random.next(words.count)] + words[random.next(words.count)]
        }
        let codes = parts.indices.filter { _ in random.next(3) == 0 }
        cases.append((label: "種 \(seed) の \(index) 件め", parts: parts, codes: codes, step: 30))
      }
    }
    var wrong: [String] = []
    for (label, parts, codes, step) in cases {
      let string = parts.joined()
      let units = Array(string.utf16)
      let bare = bareTypesetter(parts, codes: codes)
      for width in stride(from: CGFloat(20), through: 260, by: step) {
        for line in ZoneTextLayout.typeset(
          styled(parts, codes: codes, padding: padding), width: width
        ).lines {
          let end = NSMaxRange(line.range)
          guard end < units.count, units[end] != 0x0A else { continue }
          if !breaks(bare, count: units.count, from: line.range.location, at: end) {
            wrong.append("\(label): \(string) を幅 \(width) で割った行 \(line.range)")
          }
        }
      }
    }
    XCTAssertEqual(wrong.prefix(5), [])
  }

  func testWrappedLinesFitTheWidthUnlessTheyHoldOneUnbreakablePiece() {
    for parts in [
      ["see the ", "קוד ארוך", " and more words here"],
      ["הריצו את ", "git commit -m", " ואז את זה"],
      ["これは", "קוד ארוך", "の例です。続きの文もある"], ["和文の後に ", "שלום עולם", " と続く和文の段落"],
      ["abc ", "longcodeword", " tail"], ["あいうえお「", "code", "」。かきく"],
    ] {
      let string = parts.joined()
      let bare = bareTypesetter(parts, codes: [1])
      let over = stride(from: CGFloat(5), through: 200, by: 0.5).filter { width in
        ZoneTextLayout.typeset(styled(parts, padding: padding), width: width).lines.contains {
          $0.width > width + 0.001
            && CTTypesetterSuggestLineBreak(bare, $0.range.location, 0) != $0.range.length
        }
      }
      XCTAssertEqual(over, [], "\(string) を折り返すと、縮められるのに幅を超える行が出る幅")
    }
  }

  func testTheGlyphBeforeABreakInARightToLeftWordKeepsTheKerningAcrossTheBreak() throws {
    let parts = ["see the", "קוד", "مرحبا بكم"]
    let codeEnd = parts[0].utf16.count + parts[1].utf16.count
    let lines = ZoneTextLayout.typeset(styled(parts, padding: padding), width: 60).lines
    let line = try XCTUnwrap(
      lines.first { NSMaxRange($0.range) > codeEnd && NSMaxRange($0.range) < codeEnd + 5 },
      "前提: コードの後ろのアラビア語の語「مرحبا」を途中で割った行がある")
    let ground = try XCTUnwrap(line.spans(of: 1).first, "前提: 行にコードの地がある")
    let word = try XCTUnwrap(glyphs(of: 2, in: line), "前提: 行に分け目の前のアラビア語の字がある")
    let overlap = min(ground.upperBound, word.upperBound) - max(ground.lowerBound, word.lowerBound)
    XCTExpectFailure(
      "現状: 分け目をまたぐ字体の詰めが残り、分け目の前の字が詰めの分だけ寄る（code.md の「テキストエンジンの境界」）"
    ) {
      XCTAssertLessThanOrEqual(overlap, 0.01, "分け目の前の字はコードの地にかぶらない")
    }
  }

  func testLinesOfOneCharacterCodesFillTheWidth() {
    let code = ZoneTextStyle(font: mono, color: .labelColor, padding: 4)
    let typeset = ZoneTextLayout.typeset(
      ZoneStyledText(Array(repeating: ("x", code), count: 400)), width: 600)
    XCTAssertGreaterThan(typeset.lines.count, 1, "前提: 折り返す")
    for line in typeset.lines.dropLast() {
      XCTAssertLessThanOrEqual(line.width, 600)
      XCTAssertGreaterThan(line.width, 300, "\(line.range)")
    }
  }

  func testALongParagraphIsTypesetInPartsWithoutGapsOrExtraBreaks() {
    let word = "word "
    let source = String(repeating: word, count: 3_000) + "end"
    let style = ZoneTextStyle(font: NSFont.systemFont(ofSize: 12), color: .labelColor)
    let typeset = ZoneTextLayout.typeset(ZoneStyledText([(source, style)]), width: 200)
    var next = 0
    for line in typeset.lines {
      XCTAssertEqual(line.range.location, next, "行は隙間なく続く")
      XCTAssertLessThanOrEqual(line.width, 200)
      XCTAssertEqual(line.range.location % word.utf16.count, 0, "語の頭から始まる")
      next = NSMaxRange(line.range)
    }
    XCTAssertEqual(next, source.utf16.count, "段落を覆う")
  }

  func testKernAdjustsLineWidthGlyphPositionsAndWrapping() throws {
    let string = "Spell request title"
    let plain = try XCTUnwrap(
      ZoneTextLayout.typeset(
        ZoneStyledText([(string, ZoneTextStyle(font: font, color: .white))]), width: 500
      ).lines.first)
    let tight = try XCTUnwrap(
      ZoneTextLayout.typeset(
        ZoneStyledText([(string, ZoneTextStyle(font: font, color: .white, kern: -0.5))]),
        width: 500
      ).lines.first)
    let wide = try XCTUnwrap(
      ZoneTextLayout.typeset(
        ZoneStyledText([(string, ZoneTextStyle(font: font, color: .white, kern: 2.0))]),
        width: 500
      ).lines.first)

    XCTAssertLessThan(tight.width, plain.width, "負の kern は行幅を縮める")
    XCTAssertGreaterThan(wide.width, plain.width, "正の kern は行幅を広げる")
    let plainXs = plain.runs.flatMap(\.xs)
    let tightXs = tight.runs.flatMap(\.xs)
    let wideXs = wide.runs.flatMap(\.xs)
    XCTAssertEqual(tightXs.count, plainXs.count)
    XCTAssertEqual(wideXs.count, plainXs.count)
    XCTAssertLessThan(
      try XCTUnwrap(tightXs.last), try XCTUnwrap(plainXs.last), "負の kern は後続グリフを左へ寄せる")
    XCTAssertGreaterThan(
      try XCTUnwrap(wideXs.last), try XCTUnwrap(plainXs.last), "正の kern は後続グリフを右へ寄せる")
    XCTAssertLessThan(tight.x(of: 10), plain.x(of: 10), "選択やキャレットの x にも反映される")
    XCTAssertGreaterThan(wide.x(of: 10), plain.x(of: 10))

    let boundary = plain.width + 1
    let plainWrapped = ZoneTextLayout.typeset(
      ZoneStyledText([(string, ZoneTextStyle(font: font, color: .white))]), width: boundary
    ).lines
    let wideWrapped = ZoneTextLayout.typeset(
      ZoneStyledText([(string, ZoneTextStyle(font: font, color: .white, kern: 2.0))]),
      width: boundary
    ).lines
    XCTAssertEqual(plainWrapped.count, 1)
    XCTAssertGreaterThan(wideWrapped.count, 1, "正の kern が折り返し判定にも反映される")
    XCTAssertTrue(wideWrapped.allSatisfy { $0.width <= boundary }, "折り返した各行も幅に収まる")
  }
}
