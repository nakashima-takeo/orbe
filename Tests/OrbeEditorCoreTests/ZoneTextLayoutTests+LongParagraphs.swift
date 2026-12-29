import AppKit
import OrbeTestSupport
import XCTest

@testable import OrbeEditorCore

extension ZoneTextLayoutTests {
  func testLongParagraphsBreakWhereTheWholeParagraphBreaks() {
    assertBreaksMatchTheWholeParagraph(
      LongParagraph.all.map { LongParagraphLayout(input: $0, width: 120, length: 5_000) }
        + [LongParagraphLayout(input: .emoji, width: 120, length: 12_000)])
  }

  func testLongParagraphsBreakWhereTheWholeParagraphBreaksAtFullScale() throws {
    try Fuzz.skipFullScaleIfExcluded()
    assertBreaksMatchTheWholeParagraph(
      [(120.0, 5_000), (120, 12_000), (600, 12_000)].flatMap { width, length in
        LongParagraph.all.map { LongParagraphLayout(input: $0, width: width, length: length) }
      })
  }

  private func assertBreaksMatchTheWholeParagraph(_ layouts: [LongParagraphLayout]) {
    let lines = { (typeset: ZoneTypeset) in
      typeset.lines.map { "\($0.range) \($0.width) \($0.runs.map(\.xs))" }
    }
    for layout in layouts {
      let text = layout.input.text(length: layout.length, plain: plain, code: code)
      XCTAssertEqual(
        lines(ZoneTextLayout.typeset(text, width: layout.width)),
        lines(ZoneTextLayout.typeset(text, width: layout.width, window: 1 << 20)),
        "\(layout.input.name) 幅 \(layout.width) 長さ \(layout.length)")
    }
  }

  func testALongParagraphKeepsTheDirectionOfItsFirstStrongCharacter() {
    let cases: [(String, Bool)] = [
      ("א " + String(repeating: "word ", count: 2_200), true),
      (String(repeating: "1 ", count: 5_500) + "שלום", true),
      ("\u{2067}" + String(repeating: "שלום ", count: 2_200) + "\u{2069} word", false),
      ("\u{2067}" + String(repeating: "word ", count: 2_200) + "\u{2069} שלום", true),
    ]
    for (source, rightToLeft) in cases {
      let typeset = ZoneTextLayout.typeset(ZoneStyledText([(source, plain)]), width: 300)
      let first = typeset.lines[0]
      XCTAssertGreaterThan(source.utf16.count, 10_240, "前提: Core Text が既定で簡略に組む長さ")
      XCTAssertEqual(
        first.x(of: first.range.location) > first.width / 2, rightToLeft,
        "行の頭の字が右端の側にあるか: \(source.prefix(8))")
    }
  }

  func testAClusterLongerThanTheWindowIsCutAtTheWindow() {
    let source = "א" + String(repeating: "\u{05B0}", count: 20_000)
    let lines = ZoneTextLayout.typeset(ZoneStyledText([(source, plain)]), width: 300).lines
    XCTAssertGreaterThanOrEqual(lines.count, 2)
    var next = 0
    for line in lines {
      XCTAssertEqual(line.range.location, next, "行の範囲は前の行の終わりから")
      next = NSMaxRange(line.range)
    }
    XCTAssertEqual(next, source.utf16.count, "行の範囲は文の終わりまで")
  }

  func testAHeadInsideACodeClusterDoesNotSplitClusters() {
    var split: [Int] = []
    for shift in 22..<28 {
      var parts = [String(repeating: "a", count: shift) + " "]
      var codes: [Int] = []
      for k in 0..<500 {
        let filler = String(repeating: "y", count: (k * (shift + 1)) % 9)
        parts.append(k % 3 == 0 ? "word\(filler) \(k) e" : "tx \(k) e")
        codes.append(parts.count)
        parts.append("\u{0301}\u{0323}\u{0308}cd\(k)" + (k % 2 == 0 ? "e" : ""))
        parts.append(k % 2 == 0 ? "\u{0301}\u{0323}\u{0308} " : " ")
      }
      let glyphs = [0, 4].map { padding in
        ZoneTextLayout.typeset(styled(parts, codes: codes, padding: padding), width: 300).lines
          .reduce(0) { $0 + glyphCount($1) }
      }
      if glyphs[0] != glyphs[1] { split.append(shift) }
    }
    XCTAssertEqual(split, [], "字の塊を割った、段落の頭の a の数")
  }

  private var plain: ZoneTextStyle { ZoneTextStyle(font: font, color: .white) }
  private var code: ZoneTextStyle { ZoneTextStyle(font: mono, color: .red, padding: 4) }
}

private struct LongParagraphLayout {
  let input: LongParagraph
  let width: Double
  let length: Int
}

private struct LongParagraph {
  let name: String
  let unit: [(String, Bool)]
  let head: String
  let tail: String

  static let emoji = LongParagraph("emoji", [("👩‍👩‍👧‍👦 ", false), ("🏳️‍🌈", true)])

  static let all: [LongParagraph] = [
    LongParagraph("latin+code", [("word and more ", false), ("code", true), (" ", false)]),
    LongParagraph("japanese+code", [("日本語の文を書いて折り返す", false), ("x1", true), ("。", false)]),
    LongParagraph("arabic+latin", [("مرحبا بالعالم 0 hello ", false)]),
    LongParagraph("hebrew+code", [("שלום עולם 1 ", false), ("ab1", true), (" world ", false)]),
    LongParagraph("thai", [("ภาษาไทยไม่มีช่องว่าง", false)]),
    LongParagraph("lao", [("ພາສາລາວບໍ່ມີຍະຫວ່າງ", false)]),
    emoji,
    LongParagraph("open isolate", [("שלום 1 abc ", false)], head: "\u{2067}"),
    LongParagraph("open embedding", [("word 12 مرحبا 3.5 。", false)], head: "\u{202B}"),
    LongParagraph("override", [("abc 123 。( x ) ", false)], head: "\u{202E}"),
    LongParagraph("one long token", [("x", false)]),
    LongParagraph("hebrew text", [("שלום עולם זה משפט ארוך ", false)]),
    LongParagraph("arabic text", [("مرحبا بالعالم هذه جملة طويلة ", false)]),
    LongParagraph("alef", [("א ", false)]),
    LongParagraph(
      "long code in rtl",
      [("שלום ", false), ("א " + String(repeating: "ab ", count: 2_000), true)]),
    LongParagraph("neutral then hebrew", [("1 ", false)], head: "", tail: "שלום"),
    LongParagraph(
      "digits after hebrew", [("שלום ", false), ((0..<100).map { "\($0) " }.joined(), false)],
      head: "a "),
  ]

  init(_ name: String, _ unit: [(String, Bool)], head: String = "", tail: String = "") {
    self.name = name
    self.unit = unit
    self.head = head
    self.tail = tail
  }

  func text(length: Int, plain: ZoneTextStyle, code: ZoneTextStyle) -> ZoneStyledText {
    var parts: [(String, ZoneTextStyle)] = [(head, plain)]
    var count = head.utf16.count
    while count < length {
      for part in unit {
        parts.append((part.0, part.1 ? code : plain))
        count += part.0.utf16.count
      }
    }
    return ZoneStyledText(parts + [(tail, plain)])
  }
}
