import AppKit
import CoreText

final class ZoneComposition {
  let range: Range<Int>
  let typesetter: CTTypesetter
  let units: [UInt16]
  var count: Int { units.count }
  private let originals: [Int]
  private let composed: [Int]
  let owners: [Int32]
  let placeholders: Set<Int>
  let whitespace: [Bool]

  init(
    _ source: [UInt16], range: Range<Int>, styles: [ZoneTextStyle],
    from first: StyleCursor = .init(), context: Context? = nil
  ) {
    self.range = range
    var builder = Builder(
      range: range, source: source, styles: styles, from: first,
      open: context?.open ?? OpenControls())
    var clusters: ClusterStarts?
    var offset = first.offset
    for index in first.index..<styles.count {
      guard offset < range.upperBound else { break }
      let style = styles[index]
      let start = offset
      offset += style.length
      let lower = max(start, range.lowerBound)
      let upper = min(offset, range.upperBound)
      guard lower < upper, style.leadingPadding > 0 || style.trailingPadding > 0 else { continue }
      let starts = clusters ?? ClusterStarts(source, range)
      clusters = starts
      let low = max(builder.next, lower == start ? starts.boundary(atOrBefore: lower) : lower)
      let high = max(low, upper == offset ? starts.boundary(atOrAfter: upper) : upper)
      builder.plain(to: low)
      builder.isolate(
        low..<high, code: index,
        wrap: Builder.Wrap(
          initiator: Self.initiator(of: start..<offset, cutAt: lower..<upper, source, context),
          leading: lower == start ? style.leadingPadding : 0,
          trailing: upper == offset ? style.trailingPadding : 0))
    }
    builder.plain(to: range.upperBound)
    builder.finish()
    self.units = builder.units
    originals = builder.originals
    composed = builder.composed
    owners = builder.owners
    placeholders = builder.placeholders
    whitespace = builder.units.map { Unicode.Scalar($0)?.properties.isWhitespace ?? false }
    let rightToLeft = context?.rightToLeft ?? Self.isRightToLeft(source, range)
    typesetter = Self.typesetter(builder.attributed(rightToLeft: rightToLeft))
  }

  private struct ClusterStarts {
    let range: Range<Int>
    private let starts: [Bool]

    init(_ source: [UInt16], _ range: Range<Int>) {
      self.range = range
      var starts = [Bool](repeating: false, count: range.count + 1)
      var position = 0
      for character in String(decoding: source[range], as: UTF16.self) {
        starts[position] = true
        position += character.utf16.count
      }
      starts[range.count] = true
      self.starts = starts
    }

    func boundary(atOrBefore offset: Int) -> Int {
      var index = offset - range.lowerBound
      while !starts[index] { index -= 1 }
      return range.lowerBound + index
    }

    func boundary(atOrAfter offset: Int) -> Int {
      var index = offset - range.lowerBound
      while !starts[index] { index += 1 }
      return range.lowerBound + index
    }
  }

  struct Context {
    let paragraph: Range<Int>
    let rightToLeft: Bool
    let open: OpenControls
    let codes: CodeDirections
  }

  final class CodeDirections {
    private var directions: [Range<Int>: Bool] = [:]

    func isRightToLeft(_ code: Range<Int>, in source: [UInt16]) -> Bool {
      if let known = directions[code] { return known }
      let direction = ZoneComposition.isRightToLeft(
        source, code, resetsAtParagraphSeparator: false)
      directions[code] = direction
      return direction
    }
  }

  private static func initiator(
    of code: Range<Int>, cutAt part: Range<Int>, _ source: [UInt16], _ context: Context?
  ) -> UInt16 {
    guard let context else { return 0x2068 }
    let whole = code.clamped(to: context.paragraph)
    guard part != whole else { return 0x2068 }
    return context.codes.isRightToLeft(whole, in: source) ? 0x2067 : 0x2066
  }

  func original(_ index: Int) -> Int { originals[min(max(0, index), count)] }

  func composed(_ offset: Int) -> Int {
    composed[min(max(range.lowerBound, offset), range.upperBound) - range.lowerBound]
  }

  func line(_ range: Range<Int>) -> CTLine {
    guard !range.isEmpty else {
      return CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, "" as CFString, nil))
    }
    return CTTypesetterCreateLine(
      typesetter, CFRange(location: range.lowerBound, length: range.count))
  }

  func width(_ range: Range<Int>) -> CGFloat { Self.width(of: line(range)) }

  static func width(of line: CTLine) -> CGFloat {
    max(
      0,
      CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        - CGFloat(CTLineGetTrailingWhitespaceWidth(line)))
  }
}

extension ZoneComposition {
  static func typesetter(_ string: CFAttributedString) -> CTTypesetter {
    CTTypesetterCreateWithAttributedStringAndOptions(
      string, [kCTTypesetterOptionAllowUnboundedLayout: kCFBooleanTrue] as CFDictionary)!
  }

  static let styleAttribute = "OrbeZoneTextStyle"
}

private struct Builder {
  private static let inertFormat: UInt16 = 0x206F
  private static let lineSeparator: UInt16 = 0x2028

  private enum Kind {
    case text(Int)
    case control
    case placeholder(CGFloat)
  }

  let range: Range<Int>
  private let source: [UInt16]
  private let styles: [ZoneTextStyle]
  var units: [UInt16] = []
  var originals: [Int] = []
  var composed: [Int]
  var owners: [Int32] = []
  private var kinds: [(kind: Kind, font: CTFont?)] = []
  var placeholders: Set<Int> = []
  private(set) var next: Int
  private var style: StyleCursor
  private var open: OpenControls

  init(
    range: Range<Int>, source: [UInt16], styles: [ZoneTextStyle], from first: StyleCursor,
    open: OpenControls
  ) {
    self.range = range
    self.source = source
    self.styles = styles
    style = first
    self.open = open
    next = range.lowerBound
    composed = [Int](repeating: 0, count: range.count + 1)
    for unit in open.units {
      append(unit, original: range.lowerBound, owner: -1, .text(-1), nil)
    }
  }

  mutating func plain(to end: Int) {
    while next < end {
      style.advance(to: next, in: styles)
      composed[next - range.lowerBound] = units.count
      let raw = source[next]
      let unit = open.read(raw) == .overflow ? Self.inertFormat : raw
      append(unit, original: next, owner: style.index, .text(style.index), font)
      next += 1
    }
  }

  struct Wrap {
    let initiator: UInt16
    let leading: CGFloat
    let trailing: CGFloat
  }

  mutating func isolate(_ range: Range<Int>, code: Int, wrap: Wrap) {
    let (start, end) = (range.lowerBound, range.upperBound)
    let (leading, trailing) = (wrap.leading, wrap.trailing)
    let codeFont = styles[code].font
    let initiatorIndex = units.count
    composed[start - self.range.lowerBound] = initiatorIndex
    append(wrap.initiator, original: start, owner: code, .control, codeFont)
    if leading > 0 {
      placeholders.insert(units.count)
      append(0xFFFC, original: start, owner: code, .placeholder(leading), codeFont)
    }
    var inner = OpenControls()
    var overflowedIsolate = false
    for offset in range {
      style.advance(to: offset, in: styles)
      if offset > start { composed[offset - self.range.lowerBound] = units.count }
      let raw = source[offset]
      let unit: UInt16
      if OpenControls.isParagraphSeparator(raw) {
        unit =
          OpenControls.isLineBreakingParagraphSeparator(raw)
          ? Self.lineSeparator : Self.inertFormat
      } else {
        let disposition = inner.read(raw)
        if disposition == .overflow, OpenControls.isIsolate(raw) {
          overflowedIsolate = true
        }
        unit = disposition == .keep ? raw : Self.inertFormat
      }
      append(unit, original: offset, owner: code, .text(style.index), font)
    }
    if wrap.initiator == 0x2068, overflowedIsolate {
      units[initiatorIndex] =
        ZoneComposition.isRightToLeft(source, range, resetsAtParagraphSeparator: false)
        ? 0x2067 : 0x2066
    }
    next = end
    for closer in inner.closers {
      append(closer, original: end, owner: code, .control, codeFont)
    }
    if trailing > 0 {
      placeholders.insert(units.count)
      append(0xFFFC, original: end, owner: code, .placeholder(trailing), codeFont)
    }
    append(0x2069, original: end, owner: code, .control, codeFont)
    composed[end - self.range.lowerBound] = units.count
  }

  mutating func finish() {
    originals.append(range.upperBound)
    composed[range.count] = units.count
  }

  private var font: CTFont { styles[style.index].font }

  private mutating func append(
    _ unit: UInt16, original: Int, owner: Int, _ kind: Kind, _ font: CTFont?
  ) {
    units.append(unit)
    originals.append(original)
    owners.append(Int32(owner))
    kinds.append((kind, font))
  }

  func attributed(rightToLeft: Bool) -> CFAttributedString {
    let kinds = pinned(self.kinds)
    let string = units.withUnsafeBufferPointer {
      CFStringCreateWithCharacters(nil, $0.baseAddress, $0.count)!
    }
    let attributed = CFAttributedStringCreateMutable(nil, 0)!
    CFAttributedStringReplaceString(attributed, CFRange(location: 0, length: 0), string)
    CFAttributedStringBeginEditing(attributed)
    var direction: CTWritingDirection = rightToLeft ? .rightToLeft : .leftToRight
    let paragraphStyle = withUnsafeBytes(of: &direction) {
      var setting = CTParagraphStyleSetting(
        spec: .baseWritingDirection, valueSize: MemoryLayout<CTWritingDirection>.size,
        value: $0.baseAddress!)
      return CTParagraphStyleCreate(&setting, 1)
    }
    let whole = CFRange(location: 0, length: units.count)
    CFAttributedStringSetAttribute(
      attributed, whole, kCTParagraphStyleAttributeName, paragraphStyle)
    CFAttributedStringSetAttribute(
      attributed, whole, kCTLanguageAttributeName, TextLanguage.neutral as CFString)
    var start = 0
    while start < kinds.count {
      var end = start + 1
      while end < kinds.count, Self.same(kinds[start], kinds[end]) { end += 1 }
      let range = CFRange(location: start, length: end - start)
      if let font = kinds[start].font {
        CFAttributedStringSetAttribute(attributed, range, kCTFontAttributeName, font)
      }
      switch kinds[start].kind {
      case .text(let style) where style >= 0:
        CFAttributedStringSetAttribute(
          attributed, range, ZoneComposition.styleAttribute as CFString, style as NSNumber)
        if styles[style].kern != 0 {
          CFAttributedStringSetAttribute(
            attributed, range, kCTKernAttributeName, styles[style].kern as NSNumber)
        }
      case .placeholder(let width):
        CFAttributedStringSetAttribute(
          attributed, range, kCTRunDelegateAttributeName, Self.delegate(width: width))
      case .control:
        CFAttributedStringSetAttribute(
          attributed, range, kCTRunDelegateAttributeName, Self.delegate(width: 0))
      case .text: break
      }
      start = end
    }
    CFAttributedStringEndEditing(attributed)
    return attributed
  }

  private func pinned(_ kinds: [(kind: Kind, font: CTFont?)]) -> [(kind: Kind, font: CTFont?)] {
    var pinned = kinds
    var start = 0
    while start < kinds.count {
      guard case .text = kinds[start].kind, let font = kinds[start].font else {
        start += 1
        continue
      }
      var end = start + 1
      while end < kinds.count, case .text = kinds[end].kind, kinds[end].font == font { end += 1 }
      let glyphs = GlyphFonts.glyphs(ContiguousArray(units[start..<end]), font: font)
      for index in start..<end {
        pinned[index].font = glyphs.font(at: index - start) ?? font
      }
      start = end
    }
    return pinned
  }

  private static func same(_ a: (kind: Kind, font: CTFont?), _ b: (kind: Kind, font: CTFont?))
    -> Bool
  {
    guard a.font == b.font else { return false }
    switch (a.kind, b.kind) {
    case (.text(let x), .text(let y)): return x == y
    case (.control, .control): return true
    default: return false
    }
  }

  private static func delegate(width: CGFloat) -> CTRunDelegate {
    var callbacks = CTRunDelegateCallbacks(
      version: kCTRunDelegateVersion1,
      dealloc: { $0.assumingMemoryBound(to: CGFloat.self).deallocate() },
      getAscent: { _ in 0 }, getDescent: { _ in 0 },
      getWidth: { $0.assumingMemoryBound(to: CGFloat.self).pointee })
    let pointer = UnsafeMutablePointer<CGFloat>.allocate(capacity: 1)
    pointer.initialize(to: width)
    return CTRunDelegateCreate(&callbacks, pointer)!
  }
}
