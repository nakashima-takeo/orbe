import Foundation

public enum LinkDetector {
  public struct Schemes: OptionSet, Hashable, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let web = Schemes(rawValue: 1 << 0)
    public static let file = Schemes(rawValue: 1 << 1)
    public static let mailto = Schemes(rawValue: 1 << 2)
    public static let all: Schemes = [.web, .file]
  }

  public struct Link: Equatable, Sendable {
    public let range: NSRange
    public let raw: String
  }

  private enum MatchedKind {
    case web
    case file
    case mailto
  }

  @inlinable public static func mayContainLinks(
    _ line: some Sequence<UInt16>, schemes: Schemes = .all
  ) -> Bool {
    let checksAuthority = schemes.contains(.web) || schemes.contains(.file)
    let checksMailto = schemes.contains(.mailto)
    guard checksAuthority || checksMailto else { return false }
    var authorityState = 0
    var mailtoState = 0
    for unit in line {
      if checksAuthority {
        switch (authorityState, unit) {
        case (_, 0x3A): authorityState = 1
        case (1, 0x2F): authorityState = 2
        case (2, 0x2F): return true
        default: authorityState = 0
        }
      }
      if checksMailto {
        let lower = (unit >= 0x41 && unit <= 0x5A) ? (unit + 0x20) : unit
        switch (mailtoState, lower) {
        case (_, 0x6D): mailtoState = 1
        case (1, 0x61): mailtoState = 2
        case (2, 0x69): mailtoState = 3
        case (3, 0x6C): mailtoState = 4
        case (4, 0x74): mailtoState = 5
        case (5, 0x6F): mailtoState = 6
        case (6, 0x3A): return true
        default: mailtoState = 0
        }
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
      let end = scanBodyEnd(in: line, from: matched.body)
      guard end > matched.body else {
        index = line.index(after: index)
        continue
      }
      if let candidate = validatedCandidate(
        line[index..<end], bodyStart: matched.body, kind: matched.kind,
        trimsMarkdownDelimiters: false)
      {
        let raw = String(candidate)
        let start = line.utf16.distance(from: line.startIndex, to: candidate.startIndex)
        result.append(
          Link(range: NSRange(location: start, length: candidate.utf16.count), raw: raw))
      }
      index = end
    }
    return result
  }

  public static func bareURLPrefix(
    in text: String, schemes: Schemes, trimsMarkdownDelimiters: Bool = false
  ) -> Substring? {
    guard !schemes.isEmpty, let matched = schemeEnd(text, at: text.startIndex, schemes: schemes)
    else { return nil }
    let end = scanBodyEnd(in: text, from: matched.body)
    guard end > matched.body else { return nil }
    return validatedCandidate(
      text[text.startIndex..<end], bodyStart: matched.body, kind: matched.kind,
      trimsMarkdownDelimiters: trimsMarkdownDelimiters)
  }

  private static func scanBodyEnd(in text: String, from start: String.Index) -> String.Index {
    var end = start
    var parenDepth = 0
    var squareDepth = 0
    var curlyDepth = 0
    scan: while end < text.endIndex {
      let character = text[end]
      if isTerminator(character) { break }
      switch character {
      case "(": parenDepth += 1
      case ")":
        guard parenDepth > 0 else { break scan }
        parenDepth -= 1
      case "[": squareDepth += 1
      case "]":
        guard squareDepth > 0 else { break scan }
        squareDepth -= 1
      case "{": curlyDepth += 1
      case "}":
        guard curlyDepth > 0 else { break scan }
        curlyDepth -= 1
      default: break
      }
      end = text.index(after: end)
    }
    return end
  }

  private static func validatedCandidate(
    _ rawCandidate: Substring,
    bodyStart: String.Index,
    kind: MatchedKind,
    trimsMarkdownDelimiters: Bool
  ) -> Substring? {
    let candidate = trimTrailing(rawCandidate, trimsMarkdownDelimiters: trimsMarkdownDelimiters)
    guard candidate.endIndex > bodyStart else { return nil }
    switch kind {
    case .web: break
    case .file:
      guard hasFilePathStart(candidate[bodyStart...]) else { return nil }
    case .mailto:
      guard hasMailtoRecipient(candidate[bodyStart...]) else { return nil }
    }
    guard URL(string: String(candidate), encodingInvalidCharacters: true) != nil else { return nil }
    return candidate
  }

  private static func schemeEnd(
    _ line: String, at index: String.Index, schemes: Schemes
  ) -> (body: String.Index, kind: MatchedKind)? {
    if index > line.startIndex, isSchemeCharacter(line[line.index(before: index)]) {
      return nil
    }
    let rest = line[index...]
    if schemes.contains(.web) {
      if let body = matchASCIIPrefix("https://", in: rest) { return (body, .web) }
      if let body = matchASCIIPrefix("http://", in: rest) { return (body, .web) }
    }
    if schemes.contains(.mailto), let body = matchASCIIPrefix("mailto:", in: rest) {
      return (body, .mailto)
    }
    if schemes.contains(.file), rest.hasPrefix("file://") {
      let body = line.index(index, offsetBy: 7)
      if body == line.endIndex || !line.unicodeScalars[body].properties.isGraphemeExtend {
        return (body, .file)
      }
    }
    return nil
  }

  private static func matchASCIIPrefix(
    _ lowerPrefix: StaticString, in text: Substring
  ) -> String.Index? {
    let utf8 = text.utf8
    var cursor = utf8.startIndex
    let end: String.Index? = lowerPrefix.withUTF8Buffer { expected in
      for expectedByte in expected {
        guard cursor < utf8.endIndex else { return nil }
        let byte = utf8[cursor]
        let lowered = (byte >= 0x41 && byte <= 0x5A) ? (byte + 0x20) : byte
        guard lowered == expectedByte else { return nil }
        cursor = utf8.index(after: cursor)
      }
      return cursor
    }
    guard let end else { return nil }
    if end < text.endIndex, text.unicodeScalars[end].properties.isGraphemeExtend { return nil }
    return end
  }

  private static func hasFilePathStart(_ body: Substring) -> Bool {
    let scalars = body.unicodeScalars
    let suffixStart = scalars.firstIndex { $0 == "?" || $0 == "#" } ?? scalars.endIndex
    return scalars[..<suffixStart].contains("/")
  }

  private static func hasMailtoRecipient(_ body: Substring) -> Bool {
    let scalars = body.unicodeScalars
    let suffixStart = scalars.firstIndex { $0 == "?" || $0 == "#" } ?? scalars.endIndex
    let path = scalars[..<suffixStart]
    guard let at = path.firstIndex(of: "@") else { return false }
    let afterAt = path.index(after: at)
    return at > path.startIndex && afterAt < path.endIndex
  }

  private static func isSchemeCharacter(_ character: Character) -> Bool {
    guard let ascii = character.asciiValue else { return false }
    return (ascii >= 0x41 && ascii <= 0x5A) || (ascii >= 0x61 && ascii <= 0x7A)
      || (ascii >= 0x30 && ascii <= 0x39) || ascii == 0x2B || ascii == 0x2D || ascii == 0x2E
  }

  private static let terminators = Set<Character>(
    "<>\"`"
      + "、。，．！？：；｡､"
      + "（）「」『』【】〔〕〈〉《》［］｛｝｟｠｢｣"
      + "＂＇＜＞｀“”‘’〝〞〟")

  private static func isTerminator(_ character: Character) -> Bool {
    character.isWhitespace || terminators.contains(character)
  }

  private static let punctuation: Set<Character> = [".", ",", ";", ":", "!", "?", "'"]
  private static let markdownDelimiters: Set<Character> = ["*", "_", "~"]
  private static let closers: [Character: Character] = [")": "(", "]": "[", "}": "{"]

  public static func trimmingTrailingPunctuation(_ text: Substring) -> Substring {
    trimTrailing(text, trimsMarkdownDelimiters: false)
  }

  private static func trimTrailing(
    _ text: Substring, trimsMarkdownDelimiters: Bool
  ) -> Substring {
    var candidate = text
    var unmatched: [Character: Int] = [:]
    for (closer, opener) in closers {
      unmatched[closer] = candidate.reduce(0) { $0 + ($1 == closer ? 1 : $1 == opener ? -1 : 0) }
    }
    while let last = candidate.last {
      if trimsMarkdownDelimiters, last == ";",
        let entityStart = trailingNamedEntityStart(in: candidate)
      {
        candidate = candidate[..<entityStart]
      } else if punctuation.contains(last)
        || (trimsMarkdownDelimiters && markdownDelimiters.contains(last))
      {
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

  private static func trailingNamedEntityStart(in text: Substring) -> String.Index? {
    let end = text.index(before: text.endIndex)
    var cursor = end
    while cursor > text.startIndex {
      let prev = text.index(before: cursor)
      guard let ascii = text[prev].asciiValue,
        (ascii >= 0x41 && ascii <= 0x5A) || (ascii >= 0x61 && ascii <= 0x7A)
      else { break }
      cursor = prev
    }
    guard cursor < end, cursor > text.startIndex else { return nil }
    let amp = text.index(before: cursor)
    return text[amp] == "&" ? amp : nil
  }
}
