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

  private enum SchemeKind {
    case web
    case file
    case mailto
  }

  public struct Link: Equatable, Sendable {
    public let range: NSRange
    public let raw: String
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
      let end = scanBodyEnd(in: line, from: matched.body, kind: matched.kind, schemes: schemes)
      guard end > matched.body else {
        index = line.index(after: index)
        continue
      }
      if let candidate = validatedCandidate(
        line[index..<end], bodyStart: matched.body, kind: matched.kind)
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

  public static func trimmingTrailingPunctuation(_ text: Substring) -> Substring {
    var candidate = text
    var unmatched: [Character: Int] = [:]
    for (closer, opener) in closers {
      unmatched[closer] = candidate.reduce(0) { $0 + ($1 == closer ? 1 : $1 == opener ? -1 : 0) }
    }
    while let last = candidate.last {
      if last.unicodeScalars.count == 1,
        isTrailingPunctuation(last.unicodeScalars.first!)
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

  private static func isSchemeByte(_ byte: UInt8) -> Bool {
    (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A)
      || (byte >= 0x30 && byte <= 0x39) || byte == 0x2B || byte == 0x2D || byte == 0x2E
  }

  private static func isTrailingPunctuation(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x21, 0x27, 0x2C, 0x2E, 0x3A, 0x3B, 0x3F: return true
    default: return false
    }
  }

  private static func scanBodyEnd(
    in text: String, from start: String.Index, kind: SchemeKind, schemes: Schemes
  ) -> String.Index {
    var end = start
    var brackets = BracketDepths()
    var inFilePath = kind == .file
    var inMailtoRecipients = kind == .mailto
    while end < text.endIndex {
      let character = text[end]
      guard brackets.advance(character, allowsNonASCIIBrackets: inFilePath) else {
        break
      }
      if inFilePath, character == "?" || character == "#" {
        inFilePath = false
      }
      if inMailtoRecipients {
        if character == "?" || character == "#" {
          inMailtoRecipients = false
        } else if character == ";" {
          break
        } else if character == ",",
          !hasFollowingMailtoRecipient(
            in: text, from: text.index(after: end), brackets: brackets, schemes: schemes)
        {
          break
        }
      }
      end = text.index(after: end)
    }
    return end
  }

  private static func validatedCandidate(
    _ rawCandidate: Substring,
    bodyStart: String.Index,
    kind: SchemeKind
  ) -> Substring? {
    let candidate = trimmingTrailingPunctuation(rawCandidate)
    guard candidate.endIndex > bodyStart,
      isValidBody(candidate[bodyStart...], kind: kind),
      URL(string: String(candidate), encodingInvalidCharacters: true) != nil
    else { return nil }
    return candidate
  }

  private static func isValidBody(_ body: Substring, kind: SchemeKind) -> Bool {
    guard !body.isEmpty else { return false }
    switch kind {
    case .web: return true
    case .file: return hasFilePathStart(body)
    case .mailto: return hasMailtoRecipient(body)
    }
  }

  private static func schemeEnd(
    _ line: String, at index: String.Index, schemes: Schemes
  ) -> (body: String.Index, kind: SchemeKind)? {
    if index > line.startIndex, let ascii = line[line.index(before: index)].asciiValue,
      isSchemeByte(ascii)
    {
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

  private static let closers: [Character: Character] = [")": "(", "]": "[", "}": "{"]
}

extension LinkDetector {
  private static func hasFollowingMailtoRecipient(
    in text: String,
    from start: String.Index,
    brackets: BracketDepths,
    schemes: Schemes
  ) -> Bool {
    guard start < text.endIndex, schemeEnd(text, at: start, schemes: schemes) == nil else {
      return false
    }
    var cursor = start
    var lookahead = brackets
    var stopsURL = true
    while cursor < text.endIndex {
      let character = text[cursor]
      if character == "," || character == "?" || character == "#" {
        stopsURL = false
        break
      }
      if character == ";" || !lookahead.advance(character, allowsNonASCIIBrackets: false) {
        break
      }
      cursor = text.index(after: cursor)
    }
    let slice = text[start..<cursor]
    let candidate = stopsURL ? trimmingTrailingPunctuation(slice) : slice
    return isValidMailtoRecipient(candidate.unicodeScalars)
  }

  private static func hasMailtoRecipient(_ body: Substring) -> Bool {
    let scalars = body.unicodeScalars
    let suffixStart = scalars.firstIndex { $0 == "?" || $0 == "#" } ?? scalars.endIndex
    let recipients = scalars[..<suffixStart]
    guard !recipients.isEmpty else { return false }
    return recipients.split(separator: ",", omittingEmptySubsequences: false)
      .allSatisfy(isValidMailtoRecipient)
  }

  private static func isValidMailtoRecipient(
    _ recipient: Substring.UnicodeScalarView
  ) -> Bool {
    var atIndex: String.UnicodeScalarView.Index?
    for index in recipient.indices {
      let scalar = recipient[index]
      if scalar == "/" || scalar == "\\" { return false }
      if scalar == "@" {
        guard atIndex == nil else { return false }
        atIndex = index
      } else if atIndex == nil, scalar == ":" {
        return false
      }
    }
    guard let atIndex, atIndex > recipient.startIndex else { return false }
    return isValidMailtoDomain(recipient[recipient.index(after: atIndex)...])
  }

  private static func isValidMailtoDomain(
    _ domain: Substring.UnicodeScalarView
  ) -> Bool {
    guard !domain.isEmpty else { return false }
    if domain.first == "[" {
      guard domain.last == "]" else { return false }
      let inner = domain.dropFirst().dropLast()
      return !inner.isEmpty && !containsLiteralBracket(inner)
    }
    if isPercentEncodedBracket(domain.prefix(3), closing: false) {
      let afterOpen = domain.dropFirst(3)
      guard isPercentEncodedBracket(afterOpen.suffix(3), closing: true) else { return false }
      let inner = afterOpen.dropLast(3)
      return !inner.isEmpty && !containsLiteralBracket(inner)
    }
    return !domain.contains(":")
  }

  private static func containsLiteralBracket(
    _ scalars: Substring.UnicodeScalarView
  ) -> Bool {
    var index = scalars.startIndex
    while index < scalars.endIndex {
      let scalar = scalars[index]
      if scalar == "[" || scalar == "]" { return true }
      if scalar == "%", isPercentEncodedBracket(scalars[index...].prefix(3)) { return true }
      index = scalars.index(after: index)
    }
    return false
  }

  private static func isPercentEncodedBracket(
    _ scalars: Substring.UnicodeScalarView, closing: Bool? = nil
  ) -> Bool {
    var iterator = scalars.makeIterator()
    guard iterator.next() == "%", iterator.next() == "5",
      let third = iterator.next(), iterator.next() == nil
    else { return false }
    switch (closing, third) {
    case (false, "B"), (false, "b"), (nil, "B"), (nil, "b"): return true
    case (true, "D"), (true, "d"), (nil, "D"), (nil, "d"): return true
    default: return false
    }
  }
}

private struct BracketDepths {
  private static let unconditionalNonASCIITerminators = Set<Unicode.Scalar>(
    ("、。，．！？：；｡､" + "＂＇＜＞｀“”‘’〝〞〟").unicodeScalars)

  private static let nonASCIIBracketOpeners: [Unicode.Scalar: Unicode.Scalar] = [
    "（": "）", "「": "」", "『": "』", "【": "】", "〔": "〕", "〈": "〉",
    "《": "》", "［": "］", "｛": "｝", "｟": "｠", "｢": "｣",
  ]

  private static let nonASCIIBracketClosers = Set<Unicode.Scalar>(nonASCIIBracketOpeners.values)

  private var paren = 0
  private var square = 0
  private var curly = 0
  private var nonASCII: [Unicode.Scalar: Int]?

  mutating func advance(_ character: Character, allowsNonASCIIBrackets: Bool) -> Bool {
    var scalars = character.unicodeScalars.makeIterator()
    guard let scalar = scalars.next(), scalars.next() == nil else {
      return !character.isWhitespace
    }
    if scalar.value < 0x80 {
      return advanceASCII(scalar.value)
    }
    return advanceNonASCII(scalar, allowsBrackets: allowsNonASCIIBrackets)
  }

  private mutating func advanceASCII(_ value: UInt32) -> Bool {
    switch value {
    case 0x09...0x0D, 0x20, 0x22, 0x3C, 0x3E, 0x60: return false
    case 0x28: paren += 1
    case 0x29:
      guard paren > 0 else { return false }
      paren -= 1
    case 0x5B: square += 1
    case 0x5D:
      guard square > 0 else { return false }
      square -= 1
    case 0x7B: curly += 1
    case 0x7D:
      guard curly > 0 else { return false }
      curly -= 1
    default: break
    }
    return true
  }

  private mutating func advanceNonASCII(_ scalar: Unicode.Scalar, allowsBrackets: Bool) -> Bool {
    if scalar.properties.isWhitespace
      || Self.unconditionalNonASCIITerminators.contains(scalar)
    {
      return false
    }
    if let closer = Self.nonASCIIBracketOpeners[scalar] {
      guard allowsBrackets else { return false }
      if nonASCII == nil {
        nonASCII = [closer: 1]
      } else {
        nonASCII?[closer, default: 0] += 1
      }
      return true
    }
    if Self.nonASCIIBracketClosers.contains(scalar) {
      guard allowsBrackets, let count = nonASCII?[scalar], count > 0 else { return false }
      nonASCII?[scalar] = count - 1
      return true
    }
    return true
  }
}
