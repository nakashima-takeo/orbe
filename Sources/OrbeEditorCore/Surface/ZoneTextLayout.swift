import AppKit
import CoreText

public enum ZoneTextLayout {
  public struct TypesetLine {
    public let range: NSRange
    public let width: CGFloat
    public let runs: [GlyphRun]
    let line: CTLine
    let composedRange: Range<Int>
    let composition: ZoneComposition
    private let grounds: [Int: [Range<CGFloat>]]

    init(_ composition: ZoneComposition, _ composedRange: Range<Int>) {
      let line = composition.line(composedRange)
      let lower = composition.original(composedRange.lowerBound)
      self.line = line
      self.composedRange = composedRange
      self.composition = composition
      range = NSRange(
        location: lower, length: composition.original(composedRange.upperBound) - lower)
      width = ZoneComposition.width(of: line)
      runs = Self.runs(of: line)
      grounds = Self.grounds(of: line, composedRange, composition)
    }

    public func spans(of style: Int) -> [Range<CGFloat>] { grounds[style] ?? [] }

    public func offset(atX x: CGFloat) -> Int {
      guard x > 0 else { return range.location }
      guard x < width else { return NSMaxRange(range) }
      var edge: Int?
      forEachGlyph { index, extent in
        if edge == nil, composition.placeholders.contains(index), extent.contains(x) {
          edge = composition.original(index)
        }
      }
      let offset =
        edge
        ?? composition.original(CTLineGetStringIndexForPosition(line, CGPoint(x: x, y: 0)))
      return min(max(range.location, offset), NSMaxRange(range))
    }

    public func x(of offset: Int) -> CGFloat {
      let clamped = min(max(range.location, offset), NSMaxRange(range))
      let index = min(
        max(composedRange.lowerBound, composition.composed(clamped)), composedRange.upperBound)
      return CTLineGetOffsetForStringIndex(line, index, nil)
    }

    private static func grounds(
      of line: CTLine, _ composedRange: Range<Int>, _ composition: ZoneComposition
    ) -> [Int: [Range<CGFloat>]] {
      let hanging = hangingStart(composedRange, composition)
      var glyphs: [(x: Range<CGFloat>, owner: Int32)] = []
      forEachGlyph(of: line) { index, x in
        guard index < hanging, !x.isEmpty else { return }
        glyphs.append((x, composition.owners[index]))
      }
      glyphs.sort { $0.x.lowerBound < $1.x.lowerBound }
      var grounds: [Int: [Range<CGFloat>]] = [:]
      var open: (owner: Int32, x: Range<CGFloat>)?
      for glyph in glyphs {
        if let current = open, current.owner == glyph.owner {
          open = (
            current.owner, current.x.lowerBound..<max(current.x.upperBound, glyph.x.upperBound)
          )
          continue
        }
        if let current = open, current.owner >= 0 {
          grounds[Int(current.owner), default: []].append(current.x)
        }
        open = (glyph.owner, glyph.x)
      }
      if let current = open, current.owner >= 0 {
        grounds[Int(current.owner), default: []].append(current.x)
      }
      return grounds
    }

    private static func runs(of line: CTLine) -> [GlyphRun] {
      (CTLineGetGlyphRuns(line) as? [CTRun] ?? []).compactMap { run in
        let attributes = CTRunGetAttributes(run) as NSDictionary
        let count = CTRunGetGlyphCount(run)
        guard count > 0, let style = attributes[ZoneComposition.styleAttribute] as? Int,
          let value = attributes[kCTFontAttributeName]
        else { return nil }
        var glyphs = [CGGlyph](repeating: 0, count: count)
        var positions = [CGPoint](repeating: .zero, count: count)
        let all = CFRange(location: 0, length: count)
        CTRunGetGlyphs(run, all, &glyphs)
        CTRunGetPositions(run, all, &positions)
        let raised = positions.contains { $0.y != 0 }
        return GlyphRun(
          // swiftlint:disable:next force_cast
          style: style, font: value as! CTFont, glyphs: glyphs,
          xs: positions.map { Float($0.x) }, ys: raised ? positions.map { Float($0.y) } : [])
      }
    }

    var hangingStart: Int { Self.hangingStart(composedRange, composition) }

    private static func hangingStart(_ composedRange: Range<Int>, _ composition: ZoneComposition)
      -> Int
    {
      var index = composedRange.upperBound
      while index > composedRange.lowerBound, composition.whitespace[index - 1] { index -= 1 }
      return index
    }

    func forEachGlyph(_ body: (Int, Range<CGFloat>) -> Void) {
      Self.forEachGlyph(of: line, body)
    }

    private static func forEachGlyph(of line: CTLine, _ body: (Int, Range<CGFloat>) -> Void) {
      for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
        let count = CTRunGetGlyphCount(run)
        guard count > 0 else { continue }
        var positions = [CGPoint](repeating: .zero, count: count)
        var advances = [CGSize](repeating: .zero, count: count)
        var indices = [CFIndex](repeating: 0, count: count)
        let all = CFRange(location: 0, length: count)
        CTRunGetPositions(run, all, &positions)
        CTRunGetAdvances(run, all, &advances)
        CTRunGetStringIndices(run, all, &indices)
        for i in 0..<count {
          let lower = positions[i].x
          body(indices[i], lower..<max(lower, lower + advances[i].width))
        }
      }
    }
  }

  public struct GlyphRun {
    public let style: Int
    public let font: CTFont
    public let glyphs: [CGGlyph]
    public let xs: [Float]
    public let ys: [Float]
  }

  public static func typeset(_ text: ZoneStyledText, width: CGFloat) -> ZoneTypeset {
    typeset(text, width: width, window: 4_096)
  }

  static func typeset(_ text: ZoneStyledText, width: CGFloat, window: Int) -> ZoneTypeset {
    let units = Array(text.string.utf16)
    let bareStyles = text.styles.map(\.bare)
    var lines: [TypesetLine] = []
    var start = 0
    var first = StyleCursor()
    repeat {
      let span = paragraphSpan(around: start, in: units)
      first.advance(to: span.lowerBound, in: text.styles)
      guard !span.isEmpty else {
        let composition = ZoneComposition(units, range: span, styles: text.styles, from: first)
        lines.append(TypesetLine(composition, 0..<0))
        start = span.upperBound + 1
        continue
      }
      let rightToLeft = ZoneComposition.isRightToLeft(units, span)
      let codes = ZoneComposition.CodeDirections()
      var carried = (
        head: CarriedControls(units, styles: text.styles, from: span.lowerBound, style: first),
        line: CarriedControls(units, styles: text.styles, from: span.lowerBound, style: first)
      )
      var lineStart = span.lowerBound
      var size = window
      while lineStart < span.upperBound {
        var end = min(span.upperBound, lineStart + size)
        if end < span.upperBound, UTF16.isLeadSurrogate(units[end - 1]) { end -= 1 }
        let head = clusterBoundary(
          atOrAfter: max(span.lowerBound, lineStart - margin), before: lineStart,
          from: lineHead(atOrBefore: lineStart - margin, in: lines, span: span), in: units)
        carried.head.read(to: head)
        carried.line.read(to: lineStart)
        let composition = ZoneComposition(
          units, range: head..<end, styles: text.styles, from: carried.head.style,
          context: .init(
            paragraph: span, rightToLeft: rightToLeft, open: carried.head.composed, codes: codes))
        let bare = ZoneComposition(
          units, range: lineStart..<end, styles: bareStyles, from: carried.line.style,
          context: .init(
            paragraph: span, rightToLeft: rightToLeft, open: carried.line.bare, codes: codes))
        let made = wrap(composition, breakingAs: bare, width: width)
        let taken =
          end == span.upperBound
          ? made[...] : made.prefix { NSMaxRange($0.range) <= end - margin }
        if taken.isEmpty, let line = made.first, NSMaxRange(line.range) == end {
          lines.append(line)
          lineStart = end
          size = window
          continue
        }
        guard let last = taken.last else {
          size *= 2
          continue
        }
        lines += taken
        lineStart = NSMaxRange(last.range)
        size = window
      }
      start = span.upperBound + 1
    } while start <= units.count
    return ZoneTypeset(text, lines: lines)
  }

  private static func lineHead(atOrBefore position: Int, in lines: [TypesetLine], span: Range<Int>)
    -> Int
  {
    guard position > span.lowerBound else { return span.lowerBound }
    let line = lines.last { $0.range.location <= position }
    return max(span.lowerBound, line?.range.location ?? span.lowerBound)
  }

  private static func clusterBoundary(
    atOrAfter position: Int, before limit: Int, from known: Int, in units: [UInt16]
  ) -> Int {
    var offset = known
    for character in String(decoding: units[known..<limit], as: UTF16.self) {
      if offset >= position { return offset }
      offset += character.utf16.count
    }
    return limit
  }

  private static let margin = 512

  public static func line(_ runs: [ZoneTextRun]) -> TypesetLine {
    let text = ZoneStyledText(
      runs.map { ($0.string, ZoneTextStyle(font: $0.font, color: $0.color)) })
    let units = Array(text.string.utf16)
    let composition = ZoneComposition(units, range: 0..<units.count, styles: text.styles)
    return TypesetLine(composition, 0..<composition.count)
  }

  public static func width(_ runs: [ZoneTextRun]) -> CGFloat {
    line(runs).width
  }

  private static func wrap(
    _ composition: ZoneComposition, breakingAs bare: ZoneComposition, width: CGFloat
  ) -> [TypesetLine] {
    let part = bare.range
    let limit = Double(max(1, width))
    var lines: [TypesetLine] = []
    var start = part.lowerBound
    while start < part.upperBound {
      let from = bare.composed(start)
      let breakAt = { (width: Double) in
        start + max(1, CTTypesetterSuggestLineBreak(bare.typesetter, from, max(0, width)))
      }
      let composed = { (end: Int) in composition.composed(start)..<composition.composed(end) }
      var available = limit
      var end = breakAt(available)
      var lineWidth = Double(composition.width(composed(end)))
      while lineWidth > limit {
        let bareWidth = Double(bare.width(from..<bare.composed(end)))
        available = max(
          min(available - (lineWidth - limit), bareWidth), bareWidth * limit / lineWidth)
        var shorter = breakAt(available)
        var step = 1.0
        while shorter >= end, available > 0 {
          available -= step
          step *= 2
          shorter = breakAt(available)
        }
        guard shorter < end else { break }
        end = shorter
        lineWidth = Double(composition.width(composed(end)))
      }
      lines.append(TypesetLine(composition, composed(end)))
      start = end
    }
    return lines
  }

  private static func paragraphSpan(around offset: Int, in units: [UInt16]) -> Range<Int> {
    let start = units[..<offset].lastIndex(of: 0x0A).map { $0 + 1 } ?? 0
    return start..<(units[offset...].firstIndex(of: 0x0A) ?? units.count)
  }
}
