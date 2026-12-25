import Foundation

public enum LinkDetector {
  public struct Schemes: OptionSet, Hashable, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let web = Schemes(rawValue: 1 << 0)
    public static let file = Schemes(rawValue: 1 << 1)
    public static let all: Schemes = [.web, .file]
  }

  public struct Link: Equatable, Sendable {
    public let range: NSRange
    public let raw: String
  }

  @inlinable public static func mayContainLinks(_ line: some Sequence<UInt16>) -> Bool {
    var matched = 0
    for unit in line {
      switch (matched, unit) {
      case (_, 0x3A): matched = 1
      case (1, 0x2F): matched = 2
      case (2, 0x2F): return true
      default: matched = 0
      }
    }
    return false
  }

  public static func links(in line: String, schemes: Schemes) -> [Link] {
    guard !schemes.isEmpty else { return [] }
    var result: [Link] = []
    var index = line.startIndex
    while index < line.endIndex {
      guard let matched = schemeEnd(line, at: index, schemes: schemes) else {
        index = line.index(after: index)
        continue
      }
      var end = matched.body
      while end < line.endIndex, !isTerminator(line[end]) { end = line.index(after: end) }
      guard end > matched.body else {
        index = line.index(after: index)
        continue
      }
      let candidate = trimmingTrailingPunctuation(line[index..<end])
      if candidate.endIndex > matched.body,
        !matched.isFile || hasFilePathStart(candidate[matched.body...])
      {
        let raw = String(candidate)
        if URL(string: raw, encodingInvalidCharacters: true) != nil {
          let start = line.utf16.distance(from: line.startIndex, to: candidate.startIndex)
          result.append(
            Link(range: NSRange(location: start, length: candidate.utf16.count), raw: raw))
        }
      }
      index = end
    }
    return result
  }

  private static func schemeEnd(
    _ line: String, at index: String.Index, schemes: Schemes
  ) -> (body: String.Index, isFile: Bool)? {
    if index > line.startIndex, isSchemeCharacter(line[line.index(before: index)]) {
      return nil
    }
    let rest = line[index...]
    if schemes.contains(.web) {
      for scheme in ["https://", "http://"] where rest.hasPrefix(scheme) {
        return (line.index(index, offsetBy: scheme.count), false)
      }
    }
    if schemes.contains(.file), rest.hasPrefix("file://") {
      return (line.index(index, offsetBy: 7), true)
    }
    return nil
  }

  private static func hasFilePathStart(_ body: Substring) -> Bool {
    let scalars = body.unicodeScalars
    let suffixStart = scalars.firstIndex { $0 == "?" || $0 == "#" } ?? scalars.endIndex
    return scalars[..<suffixStart].contains("/")
  }

  private static func isSchemeCharacter(_ character: Character) -> Bool {
    guard let ascii = character.asciiValue else { return false }
    return (ascii >= 0x41 && ascii <= 0x5A) || (ascii >= 0x61 && ascii <= 0x7A)
      || (ascii >= 0x30 && ascii <= 0x39) || ascii == 0x2B || ascii == 0x2D || ascii == 0x2E
  }

  private static func isTerminator(_ character: Character) -> Bool {
    character.isWhitespace || character == "<" || character == ">" || character == "\""
      || character == "`"
  }

  private static let punctuation: Set<Character> = [".", ",", ";", ":", "!", "?", "'"]
  private static let closers: [Character: Character] = [")": "(", "]": "[", "}": "{"]

  public static func trimmingTrailingPunctuation(_ text: Substring) -> Substring {
    var candidate = text
    var unmatched: [Character: Int] = [:]
    for (closer, opener) in closers {
      unmatched[closer] = candidate.reduce(0) { $0 + ($1 == closer ? 1 : $1 == opener ? -1 : 0) }
    }
    while let last = candidate.last {
      if punctuation.contains(last) {
        candidate.removeLast()
      } else if let count = unmatched[last], count > 0 {
        unmatched[last] = count - 1
        candidate.removeLast()
      } else {
        break
      }
    }
    return candidate
  }
}
