import CoreText

struct OpenControls {
  private(set) var units: [UInt16] = []

  @discardableResult
  mutating func read(_ unit: UInt16) -> Bool {
    switch unit {
    case 0x2066...0x2068, 0x202A, 0x202B, 0x202D, 0x202E: units.append(unit)
    case 0x202C: if let last = units.last, !Self.isIsolate(last) { units.removeLast() }
    case 0x2069:
      guard let isolate = units.lastIndex(where: Self.isIsolate) else { return false }
      units.removeSubrange(isolate...)
    default: break
    }
    return true
  }

  var closers: [UInt16] { units.reversed().map { Self.isIsolate($0) ? 0x2069 : 0x202C } }

  private static func isIsolate(_ unit: UInt16) -> Bool { (0x2066...0x2068).contains(unit) }
}

struct CarriedControls {
  private(set) var bare = OpenControls()
  private(set) var composed = OpenControls()
  private(set) var style: StyleCursor
  private let source: [UInt16]
  private let styles: [ZoneTextStyle]
  private var offset: Int

  init(_ source: [UInt16], styles: [ZoneTextStyle], from offset: Int, style: StyleCursor) {
    self.source = source
    self.styles = styles
    self.offset = offset
    self.style = style
  }

  mutating func read(to target: Int) {
    while offset < target {
      style.advance(to: offset, in: styles)
      let padded =
        style.index < styles.count
        && (styles[style.index].leadingPadding > 0 || styles[style.index].trailingPadding > 0)
      bare.read(source[offset])
      if !padded { composed.read(source[offset]) }
      offset += 1
    }
    style.advance(to: offset, in: styles)
  }
}

struct StyleCursor {
  private(set) var index: Int
  private(set) var offset: Int

  init(index: Int = 0, offset: Int = 0) {
    self.index = index
    self.offset = offset
  }

  mutating func advance(to position: Int, in styles: [ZoneTextStyle]) {
    while index < styles.count, offset + styles[index].length <= position {
      offset += styles[index].length
      index += 1
    }
  }
}

extension ZoneComposition {
  static func isRightToLeft(_ source: [UInt16], _ range: Range<Int>) -> Bool {
    var open = OpenControls()
    var lower = range.lowerBound
    while lower < range.upperBound {
      var upper = min(range.upperBound, lower + 4_096)
      if upper < range.upperBound, UTF16.isLeadSurrogate(source[upper - 1]) { upper -= 1 }
      let separator = source[lower..<upper].firstIndex(where: isParagraphSeparator)
      if let separator { upper = separator }
      var probe = open.units + source[lower..<upper]
      for unit in source[lower..<upper] { open.read(unit) }
      probe += open.closers
      if isRightToLeft(probe) { return true }
      guard upper < range.upperBound, isRightToLeft(probe + [0x200F]) else { return false }
      if separator != nil {
        lower = upper + 1
        open = OpenControls()
      } else {
        lower = upper
      }
    }
    return false
  }

  private static func isParagraphSeparator(_ unit: UInt16) -> Bool {
    [0x0D, 0x1C, 0x1D, 0x1E, 0x85, 0x2029].contains(unit)
  }

  private static func isRightToLeft(_ units: [UInt16]) -> Bool {
    let probe = units + [0x20]
    let string = probe.withUnsafeBufferPointer {
      CFStringCreateWithCharacters(nil, $0.baseAddress, $0.count)!
    }
    let space = probe.count - 1
    let line = CTTypesetterCreateLine(
      typesetter(CFAttributedStringCreate(nil, string, nil)),
      CFRange(location: space, length: 1))
    let run = (CTLineGetGlyphRuns(line) as? [CTRun] ?? []).first {
      let range = CTRunGetStringRange($0)
      return range.location <= space && space < range.location + range.length
    }
    return run.map { CTRunGetStatus($0).contains(.rightToLeft) } ?? false
  }
}
