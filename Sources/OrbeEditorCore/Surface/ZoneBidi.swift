import CoreText

struct OpenControls {
  static let maxDepth = 125

  enum Disposition {
    case keep
    case unmatchedIsolateEnd
    case overflow
  }

  private(set) var units: [UInt16] = []
  private var overflowIsolates = 0
  private var overflowEmbeddings = 0

  @discardableResult
  mutating func read(_ unit: UInt16) -> Disposition {
    switch unit {
    case _ where Self.isParagraphSeparator(unit):
      self = Self()
      return .keep
    case 0x2066...0x2068:
      return push(unit, isolate: true)
    case 0x202A, 0x202B, 0x202D, 0x202E:
      return push(unit, isolate: false)
    case 0x202C:
      return popEmbedding()
    case 0x2069:
      return popIsolate()
    default:
      return .keep
    }
  }

  var closers: [UInt16] { units.reversed().map { Self.isIsolate($0) ? 0x2069 : 0x202C } }

  private mutating func push(_ unit: UInt16, isolate: Bool) -> Disposition {
    guard units.count < Self.maxDepth else {
      if isolate {
        overflowIsolates += 1
      } else if overflowIsolates == 0 {
        overflowEmbeddings += 1
      }
      return .overflow
    }
    units.append(unit)
    return .keep
  }

  private mutating func popEmbedding() -> Disposition {
    guard overflowIsolates == 0 else { return .overflow }
    if overflowEmbeddings > 0 {
      overflowEmbeddings -= 1
      return .overflow
    }
    if let last = units.last, !Self.isIsolate(last) { units.removeLast() }
    return .keep
  }

  private mutating func popIsolate() -> Disposition {
    if overflowIsolates > 0 {
      overflowIsolates -= 1
      return .overflow
    }
    guard let isolate = units.lastIndex(where: Self.isIsolate) else {
      return .unmatchedIsolateEnd
    }
    overflowEmbeddings = 0
    units.removeSubrange(isolate...)
    return .keep
  }

  static func isIsolate(_ unit: UInt16) -> Bool { (0x2066...0x2068).contains(unit) }

  static func isLineBreakingParagraphSeparator(_ unit: UInt16) -> Bool {
    switch unit {
    case 0x0A, 0x0D, 0x85, 0x2029: return true
    default: return false
    }
  }

  static func isParagraphSeparator(_ unit: UInt16) -> Bool {
    isLineBreakingParagraphSeparator(unit) || (0x1C...0x1E).contains(unit)
  }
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
      let unit = source[offset]
      bare.read(unit)
      if !padded { composed.read(unit) }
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
  private static let probeLimit = 4_096

  static func isRightToLeft(
    _ source: [UInt16], _ range: Range<Int>, resetsAtParagraphSeparator: Bool = true
  ) -> Bool {
    var isolates = 0
    var probe: [UInt16] = []
    var index = range.lowerBound
    while index < range.upperBound {
      let unit = source[index]
      if skipsForDirection(
        unit, &isolates, resetsAtParagraphSeparator: resetsAtParagraphSeparator)
      {
        if let resolved = collapseSkipped(&probe) { return resolved }
        index += 1
      } else {
        let step = codePointStep(in: source, at: index, limit: range.upperBound)
        if probe.count + step > probeLimit, let resolved = resolve(&probe) {
          return resolved
        }
        probe.append(contentsOf: source[index..<index + step])
        index += step
      }
    }
    return !probe.isEmpty && isRightToLeft(probe)
  }

  private static func skipsForDirection(
    _ unit: UInt16, _ isolates: inout Int, resetsAtParagraphSeparator: Bool
  ) -> Bool {
    switch unit {
    case _ where OpenControls.isParagraphSeparator(unit):
      if resetsAtParagraphSeparator { isolates = 0 }
      return true
    case 0x2066...0x2068:
      isolates += 1
      return true
    case 0x2069:
      if isolates > 0 { isolates -= 1 }
      return true
    case 0x202A...0x202E:
      return true
    default:
      return isolates > 0
    }
  }

  private static func collapseSkipped(_ probe: inout [UInt16]) -> Bool? {
    guard let last = probe.last, last != 0x20 else { return nil }
    if probe.count == probeLimit { return resolve(&probe) }
    probe.append(0x20)
    return nil
  }

  private static func codePointStep(in source: [UInt16], at index: Int, limit: Int) -> Int {
    UTF16.isLeadSurrogate(source[index]) && index + 1 < limit
      && UTF16.isTrailSurrogate(source[index + 1]) ? 2 : 1
  }

  private static func resolve(_ probe: inout [UInt16]) -> Bool? {
    guard !probe.isEmpty else { return nil }
    if isRightToLeft(probe) { return true }
    if !isRightToLeft(probe + [0x200F]) { return false }
    probe.removeAll(keepingCapacity: true)
    return nil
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
