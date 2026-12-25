import CoreFoundation
import Foundation

public enum WordClass: Sendable {
  case regular, whitespace, separator
}

public enum WordKind: Sendable {
  case regular, separator
}

public struct Word: Equatable, Sendable {
  public var start: Int
  public var end: Int
  public var kind: WordKind
  public var nextClass: WordClass
}

public struct LineWords {
  public let units: ContiguousArray<UInt16>
  private let segments: [Range<Int>]

  public init(_ units: ContiguousArray<UInt16>) {
    self.units = units
    segments = Self.segments(of: units)
  }

  public static func wordClass(_ unit: UInt16) -> WordClass {
    if unit == 0x20 || unit == 0x09 { return .whitespace }
    return WordSeparators.units.contains(unit) ? .separator : .regular
  }

  private func wordClass(at index: Int) -> WordClass { Self.wordClass(units[index]) }

  public func previousWord(before column: Int) -> Word? {
    var kind: WordKind?
    let segment = previousSegment(atOrBefore: column - 1)
    var index = column - 1
    while index >= 0 {
      let cls = wordClass(at: index)
      if let segment, index == segment.lowerBound {
        return Word(
          start: segment.lowerBound, end: segment.upperBound, kind: .regular, nextClass: cls)
      }
      switch (cls, kind) {
      case (.regular, .separator?), (.separator, .regular?), (.whitespace, _?):
        return Word(
          start: index + 1, end: endOfWord(kind!, from: index + 1), kind: kind!, nextClass: cls)
      case (.regular, _):
        kind = .regular
      case (.separator, _):
        kind = .separator
      case (.whitespace, nil):
        break
      }
      index -= 1
    }
    return kind.map {
      Word(start: 0, end: endOfWord($0, from: 0), kind: $0, nextClass: .whitespace)
    }
  }

  public func nextWord(from column: Int) -> Word? {
    var kind: WordKind?
    let segment = nextSegment(atOrAfter: column)
    var index = column
    while index < units.count {
      let cls = wordClass(at: index)
      if let segment, index == segment.lowerBound {
        return Word(
          start: segment.lowerBound, end: segment.upperBound, kind: .regular, nextClass: cls)
      }
      switch (cls, kind) {
      case (.regular, .separator?), (.separator, .regular?), (.whitespace, _?):
        return Word(
          start: startOfWord(kind!, from: index - 1), end: index, kind: kind!, nextClass: cls)
      case (.regular, _):
        kind = .regular
      case (.separator, _):
        kind = .separator
      case (.whitespace, nil):
        break
      }
      index += 1
    }
    return kind.map {
      Word(
        start: startOfWord($0, from: units.count - 1), end: units.count, kind: $0,
        nextClass: .whitespace)
    }
  }

  private func endOfWord(_ kind: WordKind, from start: Int) -> Int {
    let segment = nextSegment(atOrAfter: start)
    var index = start
    while index < units.count {
      if let segment, index == segment.upperBound { return index }
      if Self.ends(kind, at: wordClass(at: index)) { return index }
      index += 1
    }
    return units.count
  }

  private func startOfWord(_ kind: WordKind, from start: Int) -> Int {
    let segment = previousSegment(atOrBefore: start)
    var index = start
    while index >= 0 {
      if let segment, index == segment.lowerBound { return index }
      if Self.ends(kind, at: wordClass(at: index)) { return index + 1 }
      index -= 1
    }
    return 0
  }

  private static func ends(_ kind: WordKind, at cls: WordClass) -> Bool {
    cls == .whitespace || (kind == .regular && cls == .separator)
      || (kind == .separator && cls == .regular)
  }

  private func previousSegment(atOrBefore offset: Int) -> Range<Int>? {
    segments.last { $0.lowerBound <= offset }
  }

  private func nextSegment(atOrAfter offset: Int) -> Range<Int>? {
    segments.first { $0.lowerBound >= offset }
  }

  private static func segments(of units: ContiguousArray<UInt16>) -> [Range<Int>] {
    var result: [Range<Int>] = []
    var start = 0
    while start < units.count {
      guard wordClass(units[start]) == .regular else {
        start += 1
        continue
      }
      var end = start
      var cjk = false
      while end < units.count, wordClass(units[end]) == .regular {
        if isCJK(units[end]) { cjk = true }
        end += 1
      }
      if cjk { result += tokens(units, in: start..<end) }
      start = end
    }
    return result
  }

  private static let locale = Locale(identifier: "ja")

  private static func tokens(_ units: ContiguousArray<UInt16>, in run: Range<Int>) -> [Range<Int>] {
    let string = units.withUnsafeBufferPointer {
      CFStringCreateWithCharacters(nil, $0.baseAddress! + run.lowerBound, run.count)!
    }
    let tokenizer = CFStringTokenizerCreate(
      nil, string, CFRange(location: 0, length: run.count), kCFStringTokenizerUnitWord,
      locale as CFLocale)
    var result: [Range<Int>] = []
    while CFStringTokenizerAdvanceToNextToken(tokenizer) != [] {
      let range = CFStringTokenizerGetCurrentTokenRange(tokenizer)
      let lower = run.lowerBound + range.location
      result.append(lower..<(lower + range.length))
    }
    return result
  }

  func isSegmentBoundary(at index: Int) -> Bool {
    segments.contains { $0.lowerBound == index || $0.upperBound == index }
  }

  static func isCJK(_ unit: UInt16) -> Bool {
    switch unit {
    case 0x1100...0x11FF, 0x2E80...0x2FDF, 0x3005...0x3007, 0x3021...0x3029, 0x3031...0x3035,
      0x3040...0x31FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xA960...0xA97F, 0xAC00...0xD7FF,
      0xF900...0xFAFF, 0xFF66...0xFF9F, 0xD840...0xD8BF:
      return true
    default:
      return false
    }
  }
}
