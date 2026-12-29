import AppKit
import OrbeTestSupport
import XCTest

@testable import OrbeEditorCore

final class ZoneTextLayoutTests: XCTestCase {
  let font = NSFont.systemFont(ofSize: 12)
  let mono = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
  let padding: CGFloat = 4

  func testNewlinesAlwaysBreakAndAreNotInLines() {
    let string = "一行目\n\n三行目"
    let lines = ZoneTextLayout.typeset(
      ZoneStyledText([(string, ZoneTextStyle(font: font, color: .white))]), width: 500
    ).lines
    XCTAssertEqual(
      lines.map(\.range),
      [
        NSRange(location: 0, length: 3), NSRange(location: 4, length: 0),
        NSRange(location: 5, length: 3),
      ])
  }

  func testSpansBelongToTheLinesThatHoldTheirGlyphs() {
    let text = ZoneStyledText([
      ("aaaa ", ZoneTextStyle(font: font, color: .white)),
      ("bbbb", ZoneTextStyle(font: mono, color: .red)),
      (" cccc", ZoneTextStyle(font: font, color: .white)),
    ])
    let lines = ZoneTextLayout.typeset(
      text,
      width: ZoneTextLayout.width([ZoneTextRun("aaaa bbbb", font: font, color: .white)]) + 1
    ).lines
    XCTAssertEqual(
      lines.map(\.range), [NSRange(location: 0, length: 10), NSRange(location: 10, length: 4)],
      "行末の空白は前の行に残る")
    XCTAssertEqual(lines[0].spans(of: 1).count, 1)
    XCTAssertEqual(lines[1].spans(of: 1), [])
    XCTAssertEqual(lines[1].spans(of: 2).count, 1)
  }

  func testPaddingPushesTheNeighboursAndWidensTheGround() throws {
    let parts = ["see ", "code", " here"]
    let bare = try XCTUnwrap(
      ZoneTextLayout.typeset(styled(parts, padding: 0), width: 500).lines.first)
    let padded = try XCTUnwrap(
      ZoneTextLayout.typeset(styled(parts, padding: 4), width: 500).lines.first)
    let code = try XCTUnwrap(glyphs(of: 1, in: padded))
    let ground = try XCTUnwrap(padded.spans(of: 1).first)
    XCTAssertEqual(ground.lowerBound, code.lowerBound - 4, accuracy: 0.01)
    XCTAssertEqual(ground.upperBound, code.upperBound + 4, accuracy: 0.01)
    XCTAssertEqual(
      code.lowerBound, try XCTUnwrap(glyphs(of: 1, in: bare)).lowerBound + 4, accuracy: 0.01)
    XCTAssertEqual(
      try XCTUnwrap(glyphs(of: 2, in: padded)).lowerBound,
      try XCTUnwrap(glyphs(of: 2, in: bare)).lowerBound + 8, accuracy: 0.01)
    XCTAssertEqual(padded.width, bare.width + 8, accuracy: 0.01)
    let leading = try XCTUnwrap(
      ZoneTextLayout.typeset(
        ZoneStyledText([("code", ZoneTextStyle(font: mono, color: .red, padding: 4))]),
        width: 500
      ).lines.first)
    XCTAssertEqual(try XCTUnwrap(glyphs(of: 0, in: leading)).lowerBound, 4, accuracy: 0.01)
    XCTAssertEqual(
      leading.width,
      ZoneTextLayout.width([ZoneTextRun("code", font: mono, color: .red)]) + 8, accuracy: 0.01)
  }

  func testPaddingNeverSplitsAClusterOrAGlyphPair() throws {
    let cases = [
      ("ZWJ でつないだ絵文字", "👨‍👩‍👧"), ("タミルの合字", "க்ஷ"), ("タイ文字の結合記号", "กี่"), ("タイ語の ำ", "กำ"),
      ("ラオ語の ຳ", "ກຳ"), ("右から左の字", "שלום"),
    ]
    for (name, code) in cases {
      let parts = ["see ", code, " z"]
      let bare = try XCTUnwrap(
        ZoneTextLayout.typeset(styled(parts, padding: 0), width: 500).lines.first)
      let padded = try XCTUnwrap(
        ZoneTextLayout.typeset(styled(parts, padding: 4), width: 500).lines.first)
      XCTAssertEqual(glyphCount(padded), glyphCount(bare), "\(name): 字を割らない")
      XCTAssertEqual(padded.width, bare.width + 8, accuracy: 0.01, "\(name): 幅は余白の分だけ増える")
      let (a, b) = (
        try XCTUnwrap(glyphs(of: 1, in: bare)), try XCTUnwrap(glyphs(of: 1, in: padded))
      )
      XCTAssertEqual(
        b.upperBound - b.lowerBound, a.upperBound - a.lowerBound, accuracy: 0.01,
        "\(name): コードの字の幅は変わらない")
      XCTAssertEqual(misplaced(padded, code: 1), [], name)
    }
  }

  func testPaddingStaysOutsideAClusterThatACodeBorderSplits() throws {
    for (name, parts) in [
      ("コードの頭が結合記号", ["see e", "\u{0301}x", " z"]),
      ("コードの後ろが結合記号", ["see ", "xe", "\u{0301} z"]),
    ] {
      let bare = try XCTUnwrap(
        ZoneTextLayout.typeset(styled(parts, padding: 0), width: 500).lines.first)
      let padded = try XCTUnwrap(
        ZoneTextLayout.typeset(styled(parts, padding: 4), width: 500).lines.first)
      XCTAssertEqual(glyphCount(padded), glyphCount(bare), "\(name): 字を割らない")
      XCTAssertEqual(padded.width, bare.width + 8, accuracy: 0.01, "\(name): 幅は余白の分だけ増える")
      XCTAssertEqual(misplaced(padded, code: 1), [], name)
    }
  }

  func testCodePaddingHoldsForEveryDirectionAndPosition() {
    let paragraphs = ["see the text ", "הנה הטקסט "]
    let codes = ["merges(event) ok", "מיזוג אירועים"]
    let neighbours = ["and more words", "ועוד מילים"]
    var wrong: [String] = []
    for paragraph in paragraphs {
      for code in codes {
        for neighbour in neighbours {
          let placements = [
            [code, " " + neighbour], [paragraph, code, " " + neighbour], [paragraph, code],
            [paragraph + neighbour + " ", code, " " + neighbour + " " + paragraph],
          ]
          for parts in placements {
            let index = parts.firstIndex(of: code)!
            for width in stride(from: CGFloat(60), through: 260, by: 3) {
              wrong += check(parts, code: index, width: width)
            }
          }
        }
      }
    }
    XCTAssertEqual(wrong, [])
  }

  func testCodePaddingHoldsNextToCJKAndAcrossMixedCodes() {
    let cases: [([String], [Int])] = [
      (["これは", "code", "です"], [1]), (["これは ", "code", " です"], [1]), (["見て", "กำ", "ที่นี่"], [1]),
      (["ເບິ່ງ ", "ກຳ", " ນີ້"], [1]), (["mix ", "abc שלום def", " end"], [1]),
      (["שלום ", "abc שלום def", " עולם"], [1]), (["a ", "first", "second", " b"], [1, 2]),
      (["(", "a(", "b)", ")"], [1, 2]), (["和文", "שלום", "和文"], [1]), (["a ", "co\nde", " b"], [1]),
      ([": ", "דה ו「", "。"], [1]), (["前の文 ", "」שלום「", " 後の文"], [1]),
    ]
    var wrong: [String] = []
    for (parts, codes) in cases {
      for width in stride(from: CGFloat(30), through: 200, by: 1.5) {
        for code in codes { wrong += check(parts, code: code, width: width, codes: codes) }
      }
    }
    XCTAssertEqual(wrong, [])
  }

  private static let mixedParagraphSeeds: [UInt64] = [7]

  func testRandomMixedParagraphsNeverSplitTheCodeGround() {
    assertMixedParagraphs(seeds: Self.mixedParagraphSeeds.prefix(1), count: 300)
  }

  func testRandomMixedParagraphsNeverSplitTheCodeGroundAtFullScale() throws {
    try Fuzz.skipFullScaleIfExcluded()
    assertMixedParagraphs(seeds: Self.mixedParagraphSeeds, count: 5_000)
  }

  private func assertMixedParagraphs(seeds: some Sequence<UInt64>, count: Int) {
    let words = [
      "あいう", "漢字", "abc", "de f", "אבג", "דה ו", " ", "、", "(", ")", "12", "กำ", "。", "x-y", "「",
      "」", ": ",
    ]
    var wrong: [String] = []
    for seed in seeds {
      var random = SplitMix(seed: seed)
      for index in 0..<count {
        var parts: [String] = []
        var codes: [Int] = []
        for _ in 0..<(3 + random.next(9)) {
          if random.next(3) == 0 {
            codes.append(parts.count)
            parts.append(words[random.next(words.count)] + words[random.next(words.count)])
          } else {
            parts.append(words[random.next(words.count)])
          }
        }
        guard !codes.isEmpty else { continue }
        let width = CGFloat(60 + random.next(140))
        for code in codes {
          wrong += check(parts, code: code, width: width, codes: codes).map {
            "種 \(seed) の \(index) 本め: \($0)"
          }
        }
      }
    }
    XCTAssertEqual(wrong.prefix(10), [])
  }

  func testControlCharactersInTheTextNeitherLeakNorBreakTheIsolate() throws {
    for (name, parts) in Self.controlCases {
      let string = parts.joined()
      let lines = ZoneTextLayout.typeset(
        styled(parts, padding: padding), width: 500
      ).lines
      XCTAssertEqual(lines.map(\.range), [NSRange(location: 0, length: string.utf16.count)], name)
      let line = try XCTUnwrap(lines.first)
      XCTAssertEqual(misplaced(line, code: 1), [], name)
      let bare = try XCTUnwrap(
        ZoneTextLayout.typeset(styled(parts, padding: 0), width: 500).lines.first)
      XCTAssertEqual(glyphCount(line), glyphCount(bare), "\(name): 包みの字は描かない")
      if parts[2].hasSuffix("def ghi") {
        let tail = line.runs.filter { $0.style == 2 }.flatMap(\.xs).map(CGFloat.init)
        XCTAssertEqual(tail, tail.sorted(), "\(name): コードの後ろの字は左から右に並ぶ")
      }
    }
  }

  static let controlCases: [(String, [String])] = [
    ("元の文の置き字と U+2060", ["a\u{FFFC}b ", "x\u{2060}y", " \u{FFFC} tail words"]),
    ("コードの中の閉じない上書き", ["abc ", "x\u{202E}y", " def ghi"]),
    ("コードの中の閉じない isolate", ["abc ", "x\u{2067}y", " def ghi"]),
    ("コードの中の対にならない終わり", ["abc ", "x\u{2069}y\u{202C}", " def ghi"]),
    ("右から左の段落の、コードの中の対にならない終わり", ["שלום ", "ab\u{2069}cd", " עולם"]),
    ("コードの外の閉じない始まり", ["a \u{2067}b ", "code", " c d"]),
    ("コードの外の向きの印", ["\u{200F}abc ", "co\u{200E}de", " \u{202A}def ghi"]),
  ]

  func testHitsOnThePaddingLandOnTheCodeEdgesEvenWithBidiControls() throws {
    for (name, parts) in Self.controlCases {
      let line = try XCTUnwrap(
        ZoneTextLayout.typeset(styled(parts, padding: padding), width: 500).lines.first)
      let ground = try XCTUnwrap(line.spans(of: 1).first)
      let start = parts[0].utf16.count
      let edges = [start, start + parts[1].utf16.count]
      for x in [
        ground.lowerBound + 1, ground.lowerBound + 3, ground.upperBound - 3, ground.upperBound - 1,
      ] {
        XCTAssertTrue(
          edges.contains(line.offset(atX: x)), "\(name): x \(x) の当たり \(line.offset(atX: x))")
      }
    }
  }

  func testHitsOnThePaddingLandOnTheCodeEdges() throws {
    let parts = ["see ", "code", " here"]
    let line = try XCTUnwrap(
      ZoneTextLayout.typeset(styled(parts, padding: padding), width: 500).lines
        .first)
    let ground = try XCTUnwrap(line.spans(of: 1).first)
    let code = try XCTUnwrap(glyphs(of: 1, in: line))
    XCTAssertEqual(line.offset(atX: ground.lowerBound + 1), 4, "前の余白の左半分")
    XCTAssertEqual(line.offset(atX: ground.lowerBound + 3), 4, "前の余白の右半分")
    XCTAssertEqual(line.offset(atX: code.upperBound + 1), 8, "後ろの余白の左半分")
    XCTAssertEqual(line.offset(atX: code.upperBound + 3), 8, "後ろの余白の右半分")
    XCTAssertEqual(line.x(of: 4), ground.lowerBound, accuracy: 0.01, "コードの始まりは余白の外")
    XCTAssertEqual(line.x(of: 8), ground.upperBound, accuracy: 0.01, "コードの終わりは余白の外")
    XCTAssertEqual(line.offset(atX: line.x(of: 6)), 6, "コードの中は字の境に戻る")
  }

  func testAWrappedLineIsLaidOutInTheParagraphsDirection() throws {
    for (parts, width, rightToLeft) in [
      (["see ", "שלום עולם ארוך מאוד", " z"], CGFloat(90), false),
      (["שלום ", "aaaa bbbb cccc dddd", " עולם"], 90, true),
    ] {
      let string = parts.joined()
      let styles = styled(parts, padding: padding)
      let lines = ZoneTextLayout.typeset(styles, width: width).lines
      let index = try XCTUnwrap(
        lines.lastIndex {
          $0.range.location > parts[0].utf16.count && !$0.spans(of: 1).isEmpty
            && !$0.spans(of: 2).isEmpty
        }, "前提: \(string) に、コードの続きから始まって後ろの字が並ぶ行がある")
      let line = lines[index]
      let (code, after) = (line.spans(of: 1)[0], line.spans(of: 2)[0])
      if rightToLeft {
        XCTAssertLessThanOrEqual(after.upperBound, code.lowerBound + 0.01, "\(string): 後ろの字は左")
      } else {
        XCTAssertGreaterThanOrEqual(after.lowerBound, code.upperBound - 0.01, "\(string): 後ろの字は右")
      }
    }
  }

  func testParagraphSeparatorsDoNotDecideTheDirection() throws {
    for (source, rightToLeft) in [
      ("שלום עולם.\r", true), ("שלום עולם.\u{2029}", true), ("abc\u{2029}שלום", false),
    ] {
      let line = try XCTUnwrap(
        ZoneTextLayout.typeset(
          ZoneStyledText([(source, ZoneTextStyle(font: font, color: .white))]),
          width: 500
        ).lines.first)
      XCTAssertEqual(
        line.x(of: line.range.location) > line.width / 2, rightToLeft,
        "行の頭の字が右端の側にあるか: \(source.debugDescription)")
    }
  }

  func testRunsSplitAtEveryStyle() {
    let line = ZoneTextLayout.line([
      ZoneTextRun("red", font: font, color: .red), ZoneTextRun("green", font: font, color: .green),
    ])
    XCTAssertEqual(line.runs.map(\.style), [0, 1])
  }
}
