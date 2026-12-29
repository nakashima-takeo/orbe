import Foundation

public struct SearchPreview: Equatable, Sendable {
  public let before: String
  public let match: String
  public let after: String

  public static let maxBefore = 26
  public static let maxTotal = 250
  static let beforeWindow = 200

  public init(before: String, match: String, after: String) {
    self.before = before
    self.match = match
    self.after = after
  }

  public init(line: NSString, match range: NSRange) {
    var start = max(0, range.location - Self.beforeWindow)
    if start > 0, UTF16.isTrailSurrogate(line.character(at: start)) { start += 1 }
    let before = Self.cutBefore(
      line.substring(with: NSRange(location: start, length: range.location - start)) as NSString)
    var remaining = Self.maxTotal - (before as NSString).length
    let match = Self.prefix(of: line, from: range.location, upTo: NSMaxRange(range), remaining)
    remaining -= (match as NSString).length
    let after = Self.prefix(of: line, from: NSMaxRange(range), upTo: line.length, remaining)
    self.init(before: before, match: match, after: after)
  }

  private static func prefix(of string: NSString, from start: Int, upTo end: Int, _ length: Int)
    -> String
  {
    guard length > 0 else { return "" }
    var cut = min(end, start + length)
    if cut < end, UTF16.isLeadSurrogate(string.character(at: cut - 1)) { cut -= 1 }
    return string.substring(with: NSRange(location: start, length: cut - start))
  }

  private static func cutBefore(_ text: NSString) -> String {
    let trimmed = trimmingLeadingWhitespace(text)
    guard trimmed.length >= maxBefore else { return trimmed as String }
    var cut = 0
    for boundary in boundaries(in: trimmed) {
      guard trimmed.length - boundary >= maxBefore else { break }
      cut = boundary
    }
    if cut == 0 {
      let start = trimmed.rangeOfComposedCharacterSequence(at: trimmed.length - maxBefore).location
      return "…" + trimmed.substring(from: start)
    }
    return "…" + (trimmingLeadingWhitespace(trimmed.substring(from: cut) as NSString) as String)
  }

  // swiftlint:disable:next force_try
  private static let boundary = try! NSRegularExpression(pattern: "\\b")

  private static func boundaries(in text: NSString) -> [Int] {
    boundary.matches(in: text as String, range: NSRange(location: 0, length: text.length))
      .map(\.range.location)
      .filter { $0 > 0 }
  }

  private static func trimmingLeadingWhitespace(_ text: NSString) -> NSString {
    var start = 0
    while start < text.length,
      let scalar = Unicode.Scalar(text.character(at: start)),
      scalar.properties.isWhitespace
    {
      start += 1
    }
    return text.substring(from: start) as NSString
  }
}
