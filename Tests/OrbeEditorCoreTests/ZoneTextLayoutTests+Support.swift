import AppKit
import XCTest

@testable import OrbeEditorCore

extension ZoneTextLayoutTests {
  func styled(_ parts: [String], codes: [Int]? = nil, padding: CGFloat) -> ZoneStyledText {
    let codes = codes ?? [1]
    return ZoneStyledText(
      parts.enumerated().map { index, part in
        (
          part,
          codes.contains(index)
            ? ZoneTextStyle(font: mono, color: .red, padding: padding)
            : ZoneTextStyle(font: font, color: .white)
        )
      })
  }

  func check(_ parts: [String], code: Int, width: CGFloat, codes: [Int]? = nil) -> [String] {
    let string = parts.joined()
    let lines = ZoneTextLayout.typeset(
      styled(parts, codes: codes ?? [code], padding: padding), width: width
    ).lines
    let start = parts[..<code].reduce(0) { $0 + $1.utf16.count }
    let end = start + parts[code].utf16.count
    var wrong: [String] = []
    for line in lines {
      let edges =
        (NSLocationInRange(start, line.range) ? 1 : 0)
        + (line.range.location < end && end <= NSMaxRange(line.range) ? 1 : 0)
      wrong += misplaced(line, code: code, edges: edges, in: Array(string.utf16)).map {
        "\(string) の幅 \(width) の行 \(line.range): \($0)"
      }
    }
    return wrong
  }

  func misplaced(
    _ line: ZoneTextLayout.TypesetLine, code: Int, edges: Int = 2, in units: [UInt16] = []
  ) -> [String] {
    let spans = line.spans(of: code)
    guard let glyphs = glyphs(of: code, in: line) else {
      return spans.count > 1 ? ["字の無い行で地が \(spans.count) 個"] : []
    }
    guard spans.count == 1, let ground = spans.first else { return ["地が \(spans.count) 個"] }
    var wrong: [String] = []
    let extra = (ground.upperBound - ground.lowerBound) - (glyphs.upperBound - glyphs.lowerBound)
    if abs(extra - CGFloat(edges) * padding) > 0.01 { wrong.append("余白の合計 \(extra)") }
    if ground.lowerBound > glyphs.lowerBound + 0.01 || ground.upperBound < glyphs.upperBound - 0.01
    {
      wrong.append("地 \(ground) が字 \(glyphs) を含まない")
    }
    let kerned = units.isEmpty ? nil : kernedAcrossTheBreak(line, in: units)
    for glyph in extents(in: line) where glyph.style != code {
      let allowed = glyph.offset == kerned ? Self.kerningAcrossABreak : 0.01
      if glyph.x.lowerBound < ground.upperBound - allowed
        && glyph.x.upperBound > ground.lowerBound + allowed
      {
        wrong.append("見え方 \(glyph.style) の字 \(glyph.x) が地 \(ground) にかぶる")
      }
    }
    return wrong
  }

  static let kerningAcrossABreak: CGFloat = 1.1

  func kernedAcrossTheBreak(_ line: ZoneTextLayout.TypesetLine, in units: [UInt16]) -> Int? {
    let end = NSMaxRange(line.range)
    guard end > line.range.location, end < line.composition.range.upperBound else { return nil }
    let letter = { (unit: UInt16) in
      Unicode.Scalar(unit).map { $0.properties.isAlphabetic } ?? false
    }
    let rightToLeft = { (unit: UInt16) in
      (0x0590...0x08FF).contains(unit) || (0xFB1D...0xFDFF).contains(unit)
        || (0xFE70...0xFEFF).contains(unit)
    }
    let before = units[end - 1]
    return rightToLeft(before) && letter(before) && letter(units[end]) ? end - 1 : nil
  }

  func glyphs(of style: Int, in line: ZoneTextLayout.TypesetLine) -> Range<CGFloat>? {
    let all = extents(in: line).filter { $0.style == style }.map(\.x)
    guard let lower = all.map(\.lowerBound).min(), let upper = all.map(\.upperBound).max() else {
      return nil
    }
    return lower..<upper
  }

  struct GlyphExtent {
    let style: Int
    let offset: Int
    let x: Range<CGFloat>
  }

  func extents(in line: ZoneTextLayout.TypesetLine) -> [GlyphExtent] {
    let composition = line.composition
    let hanging = line.hangingStart
    var result: [GlyphExtent] = []
    line.forEachGlyph { index, x in
      let offset = composition.original(index)
      guard index < hanging, !x.isEmpty, offset != composition.original(index + 1),
        offset < composition.range.upperBound
      else { return }
      result.append(GlyphExtent(style: Int(composition.owners[index]), offset: offset, x: x))
    }
    return result
  }

  func bareTypesetter(_ parts: [String], codes: [Int]) -> CTTypesetter {
    let attributed = NSMutableAttributedString()
    for (index, part) in parts.enumerated() {
      attributed.append(
        NSAttributedString(
          string: part,
          attributes: [
            .font: codes.contains(index) ? mono : font,
            .init(kCTLanguageAttributeName as String): TextLanguage.neutral,
          ]))
    }
    return CTTypesetterCreateWithAttributedString(attributed)
  }

  func breaks(_ typesetter: CTTypesetter, count: Int, from start: Int, at end: Int) -> Bool {
    let width = { (end: Int) -> Double in
      let line = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: end - start))
      return CTLineGetTypographicBounds(line, nil, nil, nil)
        - CTLineGetTrailingWhitespaceWidth(line)
    }
    let fitted = width(end)
    let answers = { (widths: StrideThrough<Double>) in
      widths.contains { start + CTTypesetterSuggestLineBreak(typesetter, start, $0) == end }
    }
    return answers(stride(from: max(0, fitted - 2), through: fitted + 2, by: 0.02))
      || answers(stride(from: 0, through: width(count) + 2, by: 0.1))
  }

  func glyphCount(_ line: ZoneTextLayout.TypesetLine) -> Int {
    line.runs.reduce(0) { $0 + $1.glyphs.count }
  }
}

struct SplitMix {
  var state: UInt64

  init(seed: UInt64) { state = seed }

  mutating func next(_ bound: Int) -> Int {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return Int((z ^ (z >> 31)) % UInt64(bound))
  }
}
