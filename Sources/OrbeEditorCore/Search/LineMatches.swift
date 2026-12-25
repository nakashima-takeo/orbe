import Foundation

public enum LineMatches {
  public static func ranges(
    of regex: NSRegularExpression, in line: NSString, isCancelled: () -> Bool = { false }
  ) -> [NSRange]? {
    var found: [NSRange] = []
    var cancelled = false
    regex.enumerateMatches(
      in: line as String, options: [.reportProgress],
      range: NSRange(location: 0, length: line.length)
    ) { result, _, stop in
      if let range = result?.range {
        if range.length > 0 { found.append(range) }
      } else if isCancelled() {
        cancelled = true
        stop.pointee = true
      }
    }
    return cancelled ? nil : found
  }

  public static func matches(
    of regex: NSRegularExpression, inLine line: NSString, row: Int, limit: Int = .max,
    isCancelled: () -> Bool = { false }
  ) -> [SearchMatch]? {
    guard let found = ranges(of: regex, in: line, isCancelled: isCancelled) else { return nil }
    guard !found.isEmpty else { return [] }
    let shown = displayed(line)
    let lineText = shown.length <= SearchMatch.maxLineText ? shown as String : nil
    return found.prefix(limit).map { range in
      let start = min(range.location, shown.length)
      let end = min(NSMaxRange(range), shown.length)
      return SearchMatch(
        line: row, column: range,
        preview: SearchPreview(line: shown, match: NSRange(location: start, length: end - start)),
        lineText: lineText)
    }
  }

  public static func search(
    _ text: TextRope, _ regex: NSRegularExpression, limit: Int,
    isCancelled: () -> Bool = { false }
  ) -> (matches: [SearchMatch], ranges: [NSRange])? {
    var matches: [SearchMatch] = []
    var ranges: [NSRange] = []
    var line = ContiguousArray<UInt16>()
    var row = 0
    var lineStart = 0
    var offset = 0
    func flush() -> Bool {
      let string = line.withUnsafeBufferPointer { buffer in
        buffer.baseAddress.map { NSString(characters: $0, length: buffer.count) } ?? ""
      }
      guard
        let found = Self.matches(
          of: regex, inLine: string, row: row, limit: limit - matches.count,
          isCancelled: isCancelled)
      else { return false }
      for match in found {
        matches.append(match)
        ranges.append(
          NSRange(location: lineStart + match.column.location, length: match.column.length))
      }
      return true
    }
    for unit in text.utf16 {
      if unit == 0x0A {
        guard flush() else { return nil }
        guard matches.count < limit else { break }
        if row % 256 == 0, isCancelled() { return nil }
        line.removeAll(keepingCapacity: true)
        row += 1
        lineStart = offset + 1
      } else {
        line.append(unit)
      }
      offset += 1
    }
    if matches.count < limit, !flush() { return nil }
    return isCancelled() ? nil : (matches, ranges)
  }

  static func displayed(_ line: NSString) -> NSString {
    guard line.length > 0, line.character(at: line.length - 1) == 0x0D else { return line }
    return line.substring(to: line.length - 1) as NSString
  }
}
