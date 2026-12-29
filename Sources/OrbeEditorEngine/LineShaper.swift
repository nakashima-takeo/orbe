import CoreText
import Foundation
import OrbeEditorCore

struct ShapedLine {
  struct Run {
    let font: CTFont
    let glyphs: [CGGlyph]
    let xs: [CGFloat]
    let ys: [CGFloat]
    let offsets: [ShownOffset]
  }

  let runs: [Run]
  let width: CGFloat
  let omitted: Int
  let line: CTLine
  let simple: Bool

  var carets: CaretMap {
    simple ? CaretMap(ascii: runs.flatMap(\.xs), width: width) : CaretMap(line, width: width)
  }
}

enum LineShaper {
  static let limit = 10_000
  static let headLimit = limit + Grapheme.reach

  struct Source: Hashable {
    var head: ContiguousArray<UInt16>
    var length: Int
    var map = ShownMap.identity

    var end: ShownOffset { ShownOffset(length) }

    var original: ContiguousArray<UInt16>?
    var insertedWhitespace: [Range<ShownOffset>] = []

    var body: ContiguousArray<UInt16> { original ?? head }

    func offsets(_ range: Range<Int>) -> Range<ShownOffset> {
      ShownOffset(range.lowerBound)..<ShownOffset(range.upperBound)
    }
  }

  static func source(fieldRow row: Int, in text: TextRope) -> (source: Source, start: Int) {
    let start = text.lineStart(row)
    let next = row + 1 < text.lineCount ? text.lineStart(row + 1) : nil
    return (source(start: start, next: next, in: text), start)
  }

  static func source(_ line: String) -> Source {
    let units = line.utf16
    return Source(head: ContiguousArray(units.prefix(headLimit)), length: units.count)
  }

  static func source(start: Int, next: Int?, in text: TextRope) -> Source {
    let end = next.map { $0 - 1 } ?? text.length
    var head = text.units(in: NSRange(location: start, length: min(end - start, headLimit + 1)))
    let last =
      head.count == end - start
      ? head.last : text.units(in: NSRange(location: end - 1, length: 1)).first
    let length = end - start - (last == 0x0D ? 1 : 0)
    if head.count > min(length, headLimit) { head.removeLast(head.count - min(length, headLimit)) }
    return Source(head: head, length: length)
  }

  struct Box: Hashable {
    var index: Int
    var unit: UInt16
  }

  struct Displayed: Hashable {
    var units: ContiguousArray<UInt16>
    var omitted: Int
    var boxes: [Box]

    var end: ShownOffset { ShownOffset(units.count) }

    func segment(_ range: Range<ShownOffset>, last: Bool) -> Displayed {
      let range = range.lowerBound.index..<range.upperBound.index
      guard range != 0..<units.count || !last else { return self }
      let first = boxes.firstBox(atOrAfter: range.lowerBound)
      let end = boxes.firstBox(atOrAfter: range.upperBound)
      return Displayed(
        units: ContiguousArray(units[range]), omitted: last ? omitted : 0,
        boxes: boxes[first..<end].map { Box(index: $0.index - range.lowerBound, unit: $0.unit) })
    }
  }

  static func display(_ source: Source) -> Displayed {
    let cut = source.length > limit ? graphemeCut(source.head) : source.length
    var units = ContiguousArray(source.head[0..<cut])
    var boxes: [Box] = []
    for i in units.indices {
      let u = units[i]
      if u < 0x20, u != 0x09 {
        units[i] = 0x2400 + u
      } else if u == 0x7F {
        units[i] = 0x2421
      } else if u == 0x2028 || u == 0x2029 || u == 0x85 || u == 0xFEFF {
        units[i] = 0xFFFD
      } else if isDirectionalFormat(u) {
        boxes.append(Box(index: i, unit: u))
        units[i] = 0xFFFC
      }
    }
    return Displayed(units: units, omitted: source.length - cut, boxes: boxes)
  }

  static func isDirectionalFormat(_ u: UInt16) -> Bool {
    (0x202A...0x202E).contains(u) || (0x2066...0x2069).contains(u) || u == 0x200E || u == 0x200F
      || u == 0x061C
  }

  static func boxLabel(_ u: UInt16) -> String { String(format: "[U+%04X]", u) }

  static func boxWidth(_ u: UInt16, ascii: [CGFloat]) -> CGFloat {
    func width(_ unit: UInt16) -> CGFloat { ascii[Int(unit) - 0x20] }
    var sum = width(0x5B) + width(0x55) + width(0x2B) + width(0x5D)
    for shift in [12, 8, 4, 0] {
      let digit = (u >> UInt16(shift)) & 0xF
      sum += width(digit < 10 ? 0x30 + digit : 0x41 + digit - 10)
    }
    return sum
  }

  private static func graphemeCut(_ head: ContiguousArray<UInt16>) -> Int {
    let cluster = Grapheme.cluster(
      containing: limit, count: head.count, unit: { head[$0] }, units: { ContiguousArray(head[$0]) }
    )
    return cluster.lowerBound > 0 ? cluster.lowerBound : limit
  }

  static func shape(_ source: Source, font: CTFont, tabWidth: CGFloat) -> ShapedLine {
    shape(display(source), font: font, tabWidth: tabWidth)
  }

  static func shape(_ shown: Displayed, font: CTFont, tabWidth: CGFloat) -> ShapedLine {
    let ascii = isASCII(shown.units)
    let line = makeLine(
      shown.units, boxes: shown.boxes, font: font, tabWidth: tabWidth, ascii: ascii)
    return ShapedLine(
      line, omitted: shown.omitted, boxes: shown.boxes, font: font,
      ascii: isMonospaced(font) && ascii)
  }

  private static func isMonospaced(_ font: CTFont) -> Bool {
    CTFontGetSymbolicTraits(font).contains(.traitMonoSpace)
  }

  static func isASCII(_ units: ContiguousArray<UInt16>) -> Bool {
    units.allSatisfy { $0 == 0x09 || (0x20...0x7E).contains($0) }
  }

  static func shape(_ string: String, font: CTFont) -> ShapedLine {
    let units = ContiguousArray(string.utf16)
    let ascii = isASCII(units)
    let line = makeLine(units, boxes: [], font: font, tabWidth: 0, ascii: ascii)
    return ShapedLine(
      line, omitted: 0, boxes: [], font: font, ascii: isMonospaced(font) && ascii)
  }

  private static func makeLine(
    _ units: ContiguousArray<UInt16>, boxes: [Box], font: CTFont, tabWidth: CGFloat,
    ascii: Bool
  ) -> CTLine {
    let attributed = attributed(units, font: font, tabWidth: tabWidth)
    let widths = boxes.isEmpty ? [] : GlyphFonts.asciiWidths(font)
    for box in boxes {
      CFAttributedStringSetAttribute(
        attributed, CFRange(location: box.index, length: 1), kCTRunDelegateAttributeName,
        boxDelegate(width: boxWidth(box.unit, ascii: widths), font: font))
    }
    if !units.isEmpty, !ascii || !GlyphFonts.coversASCII(font) {
      let glyphs = GlyphFonts.glyphs(units, font: font)
      var start = 0
      for end in 1...units.count where end == units.count || !glyphs.sameFont(start, end) {
        defer { start = end }
        guard let pinned = glyphs.font(at: start), pinned !== font else { continue }
        CFAttributedStringSetAttribute(
          attributed, CFRange(location: start, length: end - start), kCTFontAttributeName, pinned)
      }
    }
    return CTLineCreateWithAttributedString(attributed)
  }

  private static func attributed(
    _ units: ContiguousArray<UInt16>, font: CTFont, tabWidth: CGFloat
  ) -> CFMutableAttributedString {
    let string = units.withUnsafeBufferPointer {
      CFStringCreateWithCharacters(nil, $0.baseAddress, $0.count)!
    }
    let attributes: [CFString: Any] = [
      kCTFontAttributeName: font,
      kCTLanguageAttributeName: TextLanguage.neutral,
      kCTParagraphStyleAttributeName: paragraphStyle(tabWidth: tabWidth),
    ]
    let attributed = CFAttributedStringCreateMutable(nil, 0)!
    CFAttributedStringReplaceString(attributed, CFRange(location: 0, length: 0), string)
    CFAttributedStringSetAttributes(
      attributed, CFRange(location: 0, length: units.count), attributes as CFDictionary, true)
    return attributed
  }

  private static func paragraphStyle(tabWidth: CGFloat) -> CTParagraphStyle {
    var direction = CTWritingDirection.leftToRight
    var interval = tabWidth
    let stops = [] as CFArray
    return withUnsafeBytes(of: &direction) { directionBytes in
      withUnsafeBytes(of: &interval) { intervalBytes in
        withUnsafeBytes(of: stops) { stopsBytes in
          var settings = [
            CTParagraphStyleSetting(
              spec: .baseWritingDirection, valueSize: MemoryLayout<CTWritingDirection>.size,
              value: directionBytes.baseAddress!)
          ]
          if tabWidth > 0 {
            settings += [
              CTParagraphStyleSetting(
                spec: .defaultTabInterval, valueSize: MemoryLayout<CGFloat>.size,
                value: intervalBytes.baseAddress!),
              CTParagraphStyleSetting(
                spec: .tabStops, valueSize: MemoryLayout<CFArray>.size,
                value: stopsBytes.baseAddress!),
            ]
          }
          return CTParagraphStyleCreate(settings, settings.count)
        }
      }
    }
  }

  private struct BoxMetrics {
    var ascent: CGFloat
    var descent: CGFloat
    var width: CGFloat
  }

  private static func boxDelegate(width: CGFloat, font: CTFont) -> CTRunDelegate {
    var callbacks = CTRunDelegateCallbacks(
      version: kCTRunDelegateVersion1,
      dealloc: { $0.deallocate() },
      getAscent: { $0.load(as: BoxMetrics.self).ascent },
      getDescent: { $0.load(as: BoxMetrics.self).descent },
      getWidth: { $0.load(as: BoxMetrics.self).width })
    let metrics = UnsafeMutablePointer<BoxMetrics>.allocate(capacity: 1)
    metrics.initialize(
      to: BoxMetrics(ascent: CTFontGetAscent(font), descent: CTFontGetDescent(font), width: width))
    return CTRunDelegateCreate(&callbacks, metrics)!
  }
}

extension ShapedLine {
  fileprivate init(
    _ line: CTLine, omitted: Int, boxes: [LineShaper.Box], font: CTFont, ascii: Bool
  ) {
    var runs: [Run] = []
    for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
      let count = CTRunGetGlyphCount(run)
      guard count > 0 else { continue }
      let attributes = CTRunGetAttributes(run)
      guard let runFont = GlyphFonts.font(of: run) else { continue }
      var glyphs = [CGGlyph](repeating: 0, count: count)
      var positions = [CGPoint](repeating: .zero, count: count)
      var indices = [CFIndex](repeating: 0, count: count)
      let all = CFRange(location: 0, length: count)
      CTRunGetGlyphs(run, all, &glyphs)
      CTRunGetPositions(run, all, &positions)
      CTRunGetStringIndices(run, all, &indices)
      guard
        CFDictionaryGetValue(
          attributes, Unmanaged.passUnretained(kCTRunDelegateAttributeName).toOpaque()) == nil
      else {
        for (position, index) in zip(positions, indices) {
          guard let unit = boxes.unit(at: index) else { continue }
          for label in LineShaper.shape(LineShaper.boxLabel(unit), font: font).runs {
            runs.append(
              Run(
                font: label.font, glyphs: label.glyphs, xs: label.xs.map { $0 + position.x },
                ys: label.ys,
                offsets: Array(repeating: ShownOffset(index), count: label.glyphs.count)))
          }
        }
        continue
      }
      runs.append(
        Run(
          font: runFont, glyphs: glyphs, xs: positions.map(\.x), ys: positions.map(\.y),
          offsets: indices.map(ShownOffset.init)))
    }
    let offsets = runs.lazy.flatMap(\.offsets)
    let ordered =
      offsets.count == CTLineGetStringRange(line).length
      && zip(offsets, 0...).allSatisfy { $0.index == $1 }
    self.init(
      runs: runs, width: CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)), omitted: omitted,
      line: line, simple: ascii && ordered)
  }
}

extension ShapedLine {
  var stops: (offsets: [ShownOffset], xs: [CGFloat]) {
    (runs.flatMap(\.offsets), runs.flatMap(\.xs))
  }
}

extension [LineShaper.Box] {
  func firstBox(atOrAfter index: Int) -> Int {
    var low = 0
    var high = count
    while low < high {
      let mid = (low + high) / 2
      if self[mid].index < index { low = mid + 1 } else { high = mid }
    }
    return low
  }

  func unit(at index: Int) -> UInt16? {
    let found = firstBox(atOrAfter: index)
    return found < count && self[found].index == index ? self[found].unit : nil
  }
}
