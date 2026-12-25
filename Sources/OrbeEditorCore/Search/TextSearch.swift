import Foundation

public enum MatchRule: Equatable, Sendable {
  case find
  case word
}

public enum TextSearch {
  public static let limit = 19999

  public static func matches(
    of needle: String, in text: TextRope, rule: MatchRule = .find, limit: Int = limit,
    window: Int = scanWindow
  ) -> [NSRange] {
    search(
      SearchQuestion(needle: needle, rule: rule), in: text, from: 0, limit: limit, window: window)
  }

  public static func firstMatch(
    of needle: String, in text: TextRope, rule: MatchRule, from offset: Int,
    window: Int = scanWindow
  ) -> NSRange? {
    let question = SearchQuestion(needle: needle, rule: rule)
    return search(question, in: text, from: offset, limit: 1, window: window).first
      ?? (offset > 0 ? search(question, in: text, from: 0, limit: 1, window: window).first : nil)
  }

  public static let scanWindow = 65_536

  private static func search(
    _ question: SearchQuestion, in text: TextRope, from start: Int, limit: Int, window: Int
  ) -> [NSRange] {
    let needle = question.needle
    guard !needle.isEmpty else { return [] }
    let length = (needle as NSString).length
    let options: NSString.CompareOptions =
      question.rule == .find ? [.caseInsensitive, .literal] : [.literal]
    let overlap = (question.rule == .find ? length * 4 : length) + 1
    var boundaries = WordBoundaries(text: text)
    var result: [NSRange] = []
    var cursor = max(0, start)
    while cursor < text.length, result.count < limit {
      let base = max(0, cursor - 1)
      let end = min(text.length, base + window + overlap)
      let units = text.units(in: NSRange(location: base, length: end - base))
      let string = units.withUnsafeBufferPointer { buffer in
        buffer.baseAddress.map { NSString(characters: $0, length: buffer.count) } ?? ""
      }
      let acceptable = end == text.length ? end : end - overlap
      var local = cursor - base
      while local < string.length {
        let found = string.range(
          of: needle, options: options,
          range: NSRange(location: local, length: string.length - local))
        guard found.location != NSNotFound, base + found.location < acceptable else { break }
        if question.rule == .find
          || (boundaries.isBoundary(at: base + found.location, in: string, base: base)
            && boundaries.isBoundary(at: base + NSMaxRange(found), in: string, base: base))
        {
          result.append(NSRange(location: base + found.location, length: found.length))
          guard result.count < limit else { return result }
        }
        local = max(NSMaxRange(found), found.location + 1)
      }
      guard end < text.length else { break }
      cursor = max(base + local, acceptable)
    }
    return result
  }

  public static func isLimited(_ matches: [NSRange]) -> Bool { matches.count >= limit }

  public static func exact(in matches: [NSRange], selection: NSRange) -> Int? {
    var low = 0
    var high = matches.count
    while low < high {
      let mid = (low + high) / 2
      if matches[mid].location < selection.location { low = mid + 1 } else { high = mid }
    }
    return low < matches.count && matches[low] == selection ? low : nil
  }

  public static func first(in matches: [NSRange], from offset: Int) -> Int? {
    guard !matches.isEmpty else { return nil }
    let index = partition(matches) { $0.location >= offset }
    return index < matches.count ? index : 0
  }

  public static func last(in matches: [NSRange], upTo offset: Int) -> Int? {
    guard !matches.isEmpty else { return nil }
    let index = partition(matches) { NSMaxRange($0) > offset }
    return index > 0 ? index - 1 : matches.count - 1
  }

  public static func next(in matches: [NSRange], from selection: NSRange) -> Int? {
    first(in: matches, from: NSMaxRange(selection))
  }

  public static func previous(in matches: [NSRange], from selection: NSRange) -> Int? {
    last(in: matches, upTo: selection.location)
  }

  private static func partition(_ matches: [NSRange], _ isAfter: (NSRange) -> Bool) -> Int {
    var low = 0
    var high = matches.count
    while low < high {
      let mid = (low + high) / 2
      if isAfter(matches[mid]) { high = mid } else { low = mid + 1 }
    }
    return low
  }
}

struct WordBoundaries {
  static let reach = 1024
  private static let glance = 64

  let text: TextRope
  private var run: (range: Range<Int>, words: LineWords?)?

  init(text: TextRope) {
    self.text = text
  }

  mutating func isBoundary(at offset: Int, in string: NSString, base: Int) -> Bool {
    guard offset > 0, offset < text.length else { return true }
    func unit(_ at: Int) -> UInt16 {
      let local = at - base
      return local >= 0 && local < string.length
        ? string.character(at: local) : text.units(in: NSRange(location: at, length: 1))[0]
    }
    guard Self.isWordUnit(unit(offset - 1)), Self.isWordUnit(unit(offset)) else { return true }
    let found = segmented(around: offset)
    return found.words?.isSegmentBoundary(at: offset - found.range.lowerBound) ?? false
  }

  private static func isWordUnit(_ unit: UInt16) -> Bool {
    unit != 0x0A && unit != 0x0D && LineWords.wordClass(unit) == .regular
  }

  private mutating func segmented(around offset: Int) -> (range: Range<Int>, words: LineWords?) {
    if let run, run.range.lowerBound < offset, offset < run.range.upperBound { return run }
    var found = Self.run(around: offset, reach: Self.glance, text)
    if !found.closed { found = Self.run(around: offset, reach: Self.reach, text) }
    let units = found.units
    let words = units.contains(where: LineWords.isCJK) ? LineWords(units) : nil
    run = (found.range, words)
    return (found.range, words)
  }

  private struct Run {
    let range: Range<Int>
    let units: ContiguousArray<UInt16>
    let closed: Bool
  }

  private static func run(around offset: Int, reach: Int, _ text: TextRope) -> Run {
    let lower = max(0, offset - reach)
    let upper = min(text.length, offset + reach)
    let units = text.units(in: NSRange(location: lower, length: upper - lower))
    var start = offset - lower
    while start > 0, isWordUnit(units[start - 1]) { start -= 1 }
    var end = offset - lower
    while end < units.count, isWordUnit(units[end]) { end += 1 }
    return Run(
      range: (lower + start)..<(lower + end), units: ContiguousArray(units[start..<end]),
      closed: (start > 0 || lower == 0) && (end < units.count || upper == text.length))
  }
}
