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

  enum SchemeKind {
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

  private enum BodyScanResult {
    case end(String.Index)
    case resumeAt(String.Index)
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
      switch scanBodyEnd(in: line, from: matched.body, kind: matched.kind, schemes: schemes) {
      case .resumeAt(let next):
        index = next
      case .end(let end):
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

  static func isTrailingPunctuation(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0x21, 0x27, 0x2C, 0x2E, 0x3A, 0x3B, 0x3F: return true
    default: return false
    }
  }

  static func trimmingTrailingASCIIPunctuation(_ text: Substring) -> Substring {
    var candidate = text
    while let last = candidate.last,
      last.unicodeScalars.count == 1,
      isTrailingPunctuation(last.unicodeScalars.first!)
    {
      candidate.removeLast()
    }
    return candidate
  }

  private static func scanBodyEnd(
    in text: String, from start: String.Index, kind: SchemeKind, schemes: Schemes
  ) -> BodyScanResult {
    if kind == .mailto {
      return .end(scanMailtoBodyEnd(in: text, from: start, schemes: schemes))
    }
    enum FileSection { case authority, path, suffix }
    var end = start
    var brackets = BracketDepths()
    var section: FileSection = kind == .file ? .authority : .suffix
    while end < text.endIndex {
      if section == .authority,
        let next = nestedSchemeResumeTarget(in: text, at: end, schemes: schemes)
      {
        return .resumeAt(next)
      }
      let character = text[end]
      guard
        brackets.advance(
          character,
          allowsNonASCIIBrackets: section != .suffix,
          allowsNonASCIIPunctuationInBrackets: section == .path)
      else {
        break
      }
      if section != .suffix {
        for scalar in character.unicodeScalars {
          if scalar == "?" || scalar == "#" {
            section = .suffix
            break
          }
          if scalar == "/", section == .authority {
            section = .path
          }
        }
      }
      end = text.index(after: end)
    }
    return .end(end)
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

  static func schemeEnd(
    _ line: String, at index: String.Index, schemes: Schemes
  ) -> (body: String.Index, kind: SchemeKind)? {
    let utf8 = line.utf8
    guard index < utf8.endIndex else { return nil }
    let firstByte = utf8[index]
    switch firstByte {
    case 0x48, 0x68, 0x66, 0x4D, 0x6D: break
    default: return nil
    }
    if index > utf8.startIndex, isSchemeByte(utf8[utf8.index(before: index)]) {
      return nil
    }
    return matchScheme(line, at: index, firstByte: firstByte, schemes: schemes)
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
  private static func matchScheme(
    _ line: String, at index: String.Index, firstByte: UInt8, schemes: Schemes
  ) -> (body: String.Index, kind: SchemeKind)? {
    let rest = line[index...]
    switch firstByte {
    case 0x48, 0x68:
      guard schemes.contains(.web) else { return nil }
      if let body = matchASCIIPrefix("https://", in: rest) { return (body, .web) }
      if let body = matchASCIIPrefix("http://", in: rest) { return (body, .web) }
    case 0x4D, 0x6D:
      guard schemes.contains(.mailto), let body = matchASCIIPrefix("mailto:", in: rest) else {
        return nil
      }
      return (body, .mailto)
    case 0x66:
      guard schemes.contains(.file), rest.hasPrefix("file://") else { return nil }
      let body = line.index(index, offsetBy: 7)
      if body == line.endIndex || !line.unicodeScalars[body].properties.isGraphemeExtend {
        return (body, .file)
      }
    default: break
    }
    return nil
  }

  private static func nestedSchemeResumeTarget(
    in text: String, at position: String.Index, schemes: Schemes
  ) -> String.Index? {
    guard let nested = schemeEnd(text, at: position, schemes: schemes) else { return nil }
    if nested.kind != .file {
      return position
    }
    return nextValidSchemeInAuthority(
      in: text, nestedStart: position, nestedBody: nested.body, schemes: schemes)
  }

  private static func nextValidSchemeInAuthority(
    in text: String, nestedStart: String.Index, nestedBody: String.Index, schemes: Schemes
  ) -> String.Index? {
    var candidateStart = nestedStart
    var cursor = nestedBody
    var brackets = BracketDepths()
    while cursor < text.endIndex {
      if let deeper = schemeEnd(text, at: cursor, schemes: schemes) {
        if deeper.kind != .file {
          return cursor
        }
        candidateStart = cursor
        cursor = deeper.body
        brackets = BracketDepths()
        continue
      }
      let character = text[cursor]
      guard
        brackets.advance(
          character, allowsNonASCIIBrackets: true, allowsNonASCIIPunctuationInBrackets: false)
      else {
        return nil
      }
      for scalar in character.unicodeScalars {
        if scalar == "?" || scalar == "#" {
          return nil
        }
        if scalar == "/" {
          return candidateStart
        }
      }
      cursor = text.index(after: cursor)
    }
    return nil
  }
}
