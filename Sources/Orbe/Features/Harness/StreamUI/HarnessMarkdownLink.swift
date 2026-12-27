import Foundation
import OrbeEditorCore

enum HarnessMarkdownLink: Sendable, Equatable {
  case web(URL)
  case localPath(HarnessLocalPathReference)

  static func destination(_ text: String) -> HarnessMarkdownLink? {
    if let url = UntrustedLink(text, localHosts: []).webURL { return .web(url) }
    if let url = URL(string: text), url.scheme?.lowercased() == "file" {
      return fileURLReference(url).map(Self.localPath)
    }
    guard let written = destinationReference(text), !hasScheme(written.path) else {
      return nil
    }
    return safe(
      HarnessLocalPathReference(
        path: written.path.removingPercentEncoding ?? written.path, position: written.position)
    ).map(Self.localPath)
  }

  static func inlineCode(_ code: String) -> HarnessMarkdownLink? {
    if code.hasPrefix(filePrefix) {
      return URL(string: code).flatMap(fileURLReference).map(Self.localPath)
    }
    return pathReference(code).map(Self.localPath)
  }

  static func matches(
    in text: String, continuesBefore: Bool, continuesAfter: Bool
  ) -> [(range: Range<String.Index>, link: HarnessMarkdownLink)] {
    let scanner = PathScanner(
      text: text, continuesBefore: continuesBefore, continuesAfter: continuesAfter)
    guard LinkDetector.mayContainLinks(text.utf16, schemes: Self.detectedSchemes) else {
      return scanner.matches(in: text.startIndex..<text.endIndex)
    }
    let detected: [(range: Range<String.Index>, raw: String)] =
      LinkDetector.links(in: text, schemes: Self.detectedSchemes).compactMap { url in
        Range(url.range, in: text).map { ($0, url.raw) }
      }
    var fragmentScanner = FileFragmentScanner(
      text: text, linkStarts: Set(detected.map(\.range.lowerBound)))
    var result: [(range: Range<String.Index>, link: HarnessMarkdownLink)] = []
    var location = text.startIndex
    for item in detected {
      guard item.range.lowerBound >= location else { continue }
      result += scanner.matches(in: location..<item.range.lowerBound)
      if item.raw.hasPrefix(Self.filePrefix),
        let skippedEnd = fragmentScanner.skippedEnd(after: item.range)
      {
        location = skippedEnd
        continue
      }
      if let link = detectedURL(item.raw) { result.append((item.range, link)) }
      location = item.range.upperBound
    }
    return result + scanner.matches(in: location..<text.endIndex)
  }

  static func mayGrow(before following: String) -> Bool {
    LinkDetector.trimmingTrailingPunctuation(following[...]).isEmpty
  }

  private static let filePrefix = "file://"
  private static let detectedSchemes: LinkDetector.Schemes = [.web, .file, .mailto]

  private static func detectedURL(_ raw: String) -> HarnessMarkdownLink? {
    if raw.hasPrefix(filePrefix) {
      return URL(string: raw).flatMap(fileURLReference).map(Self.localPath)
    }
    return UntrustedLink(raw, localHosts: []).webURL.map(Self.web)
  }

  private static func destinationReference(_ text: String) -> HarnessLocalPathReference? {
    let reference = HarnessLocalPathReference.parse(text)
    guard reference?.position == nil, let hash = text.lastIndex(of: "#"),
      case let heading = text[text.index(after: hash)...], !heading.isEmpty,
      !heading.contains(where: { $0 == "/" || $0 == "." })
    else { return reference }
    let file = HarnessLocalPathReference.parse(String(text[..<hash]))
    guard let file, file.position == nil,
      RenderedFormat(URL(filePath: file.path, directoryHint: .notDirectory)) == .markdown
    else { return file }
    return HarnessLocalPathReference(path: file.path, position: .heading(String(heading)))
  }

  private static func fileURLReference(_ url: URL) -> HarnessLocalPathReference? {
    guard ["", "localhost"].contains((url.host ?? "").lowercased()),
      url.query(percentEncoded: true) == nil
    else { return nil }
    let path = url.path(percentEncoded: false)
    guard let fragment = url.fragment(percentEncoded: true) else {
      return HarnessLocalPathReference.parse(path).flatMap(safe)
    }
    guard !path.isEmpty, let lines = UntrustedLink.LineTarget.parse(fragment) else { return nil }
    return safe(HarnessLocalPathReference(path: path, position: .pointed(.file(lines))))
  }

  private static func pathReference(_ text: String) -> HarnessLocalPathReference? {
    guard let reference = HarnessLocalPathReference.parse(text),
      reference.position != nil || reference.path.contains(where: { $0 == "/" || $0 == "." }),
      reference.path.contains(where: \.isLetter), !isRootLevel(reference.path)
    else { return nil }
    return safe(reference)
  }

  private static func isRootLevel(_ path: String) -> Bool {
    path.hasPrefix("/") && path.split(separator: "/").count < 2
  }

  private static func safe(_ reference: HarnessLocalPathReference) -> HarnessLocalPathReference? {
    reference.path.unicodeScalars.contains(where: UntrustedLink.isUnsafeCharacter)
      ? nil : reference
  }

  private static func hasScheme(_ text: String) -> Bool {
    guard let colon = text.firstIndex(of: ":"), let first = text.first, first.isASCII,
      first.isLetter
    else { return false }
    return text[..<colon].allSatisfy {
      $0.isASCII && ($0.isLetter || $0.isNumber || "+-.".contains($0))
    }
  }

  private struct PathScanner {
    let text: String
    let continuesBefore: Bool
    let continuesAfter: Bool

    private static let separators: Set<Character> = ["<", ">", "\"", "`", "|", ",", ";"]
    private static let leadingPunctuation: Set<Character> = ["(", "[", "{", "'", ":"]
    private static let outerDelimiters = Set<Character>(
      ",;:\"'()[]{}、。，．：・！？（）「」『』【】")
    private static let sentenceEnders: Set<Character> = [".", "!", "?"]

    func matches(
      in range: Range<String.Index>
    ) -> [(range: Range<String.Index>, link: HarnessMarkdownLink)] {
      text[range].split(whereSeparator: Self.isSeparator).compactMap { token in
        let fragment = LinkDetector.trimmingTrailingPunctuation(
          token.drop(while: Self.leadingPunctuation.contains))
        guard isWhole(fragment), let reference = pathReference(String(fragment)) else {
          return nil
        }
        return (fragment.startIndex..<fragment.endIndex, .localPath(reference))
      }
    }

    private static func isSeparator(_ character: Character) -> Bool {
      !character.isASCII || character.isWhitespace || separators.contains(character)
    }

    private func isWhole(_ fragment: Substring) -> Bool {
      guard let first = fragment.first, let last = fragment.last else { return false }
      if first == "/" || first == "." {
        let isDelimited =
          fragment.startIndex == text.startIndex
          ? !continuesBefore
          : Self.isOuterDelimiter(text[text.index(before: fragment.startIndex)])
        guard isDelimited else { return false }
      }
      guard last == "/" else { return true }
      var end = fragment.endIndex
      if end < text.endIndex, Self.sentenceEnders.contains(text[end]) {
        end = text.index(after: end)
      }
      return end == text.endIndex ? !continuesAfter : Self.isOuterDelimiter(text[end])
    }

    private static func isOuterDelimiter(_ character: Character) -> Bool {
      character.isWhitespace || outerDelimiters.contains(character)
    }
  }
}

struct HarnessMarkdownLinkResolver: MarkdownLinkResolver {
  private var nextLinkId = 0

  mutating func beginInlineContainer() {
    nextLinkId = 0
  }

  mutating func resolveDestination(_ raw: String) -> HarnessMarkdownLinkSpan? {
    HarnessMarkdownLink.destination(raw).map { span(for: $0) }
  }

  mutating func resolveInlineCode(_ code: String) -> HarnessMarkdownLinkSpan? {
    HarnessMarkdownLink.inlineCode(code).map { span(for: $0) }
  }

  mutating func detectLinks(
    in text: String, continuesBefore: Bool, continuesAfter: Bool
  ) -> [(range: Range<String.Index>, link: HarnessMarkdownLinkSpan)] {
    HarnessMarkdownLink.matches(
      in: text, continuesBefore: continuesBefore, continuesAfter: continuesAfter
    ).map { match in
      (range: match.range, link: span(for: match.link))
    }
  }

  private mutating func span(for link: HarnessMarkdownLink) -> HarnessMarkdownLinkSpan {
    let id = nextLinkId
    nextLinkId += 1
    return HarnessMarkdownLinkSpan(link: link, id: id)
  }
}

private struct ASCIIBracketDepths {
  var paren = 0
  var square = 0
  var curly = 0

  mutating func advance(_ character: Character) -> Bool {
    switch character {
    case "(": paren += 1
    case ")":
      guard paren > 0 else { return false }
      paren -= 1
    case "[": square += 1
    case "]":
      guard square > 0 else { return false }
      square -= 1
    case "{": curly += 1
    case "}":
      guard curly > 0 else { return false }
      curly -= 1
    default: break
    }
    return true
  }
}

private extension HarnessMarkdownLink {
  struct FileFragmentScanner {
    let text: String
    let linkStarts: Set<String.Index>
    private var closingIndex: [String.Index: String.Index]?

    private static let pairedClosers: [Character: Character] = [
      "（": "）", "「": "」", "『": "』", "【": "】", "〔": "〕",
      "〈": "〉", "《": "》", "［": "］", "｛": "｝", "｟": "｠",
      "｢": "｣", "＜": "＞", "“": "”", "‘": "’", "〝": "〟",
      "＂": "＂", "＇": "＇",
    ]
    private static let clauseTerminators = Set<Character>(
      "、。，．！？：；｡､）」「』】〕〉》］｝｠｣＞”’〞〟｀")
    private static let asciiTerminators: Set<Character> = ["<", ">", "\"", "`", "|", ",", ";"]

    mutating func skippedEnd(after range: Range<String.Index>) -> String.Index? {
      guard range.upperBound < text.endIndex,
        let closer = Self.pairedClosers[text[range.upperBound]]
      else { return nil }
      let endsWithSlash = text[range].hasSuffix("/")
      guard let firstClose = closing(for: range.upperBound) else {
        guard endsWithSlash, closer != text[range.upperBound] else { return nil }
        return scanUnclosedFragmentEnd(from: range.upperBound)
      }
      var committedEnd: String.Index? = endsWithSlash ? text.index(after: firstClose) : nil
      var cursor = text.index(after: firstClose)
      while let next = advanceFragment(from: cursor, committedEnd: &committedEnd) {
        cursor = next
      }
      return committedEnd
    }

    private mutating func advanceFragment(
      from cursor: String.Index, committedEnd: inout String.Index?
    ) -> String.Index? {
      guard cursor < text.endIndex else { return nil }
      if let contEnd = scanASCIIContinuation(from: cursor) {
        committedEnd = contEnd
        return contEnd
      }
      let followsSlash = committedEnd != nil && text[text.index(before: cursor)] == "/"
      if followsSlash, let nextSegment = Self.scanNonASCIISegment(in: text, from: cursor) {
        committedEnd = nextSegment
        return nextSegment
      }
      guard let chain = advanceBracketChain(from: cursor, commitFirst: followsSlash) else {
        return nil
      }
      if let committed = chain.committed { committedEnd = committed }
      guard let contEnd = scanASCIIContinuation(from: chain.end) else { return nil }
      committedEnd = contEnd
      return contEnd
    }

    private mutating func advanceBracketChain(
      from start: String.Index, commitFirst: Bool
    ) -> (end: String.Index, committed: String.Index?)? {
      guard let closer = Self.pairedClosers[text[start]] else { return nil }
      guard let firstClose = closing(for: start) else {
        guard commitFirst, closer != text[start] else { return nil }
        let unclosedEnd = scanUnclosedFragmentEnd(from: start)
        return (end: unclosedEnd, committed: unclosedEnd)
      }
      var cursor = text.index(after: firstClose)
      let committed = commitFirst ? cursor : nil
      while cursor < text.endIndex, Self.pairedClosers[text[cursor]] != nil,
        let close = closing(for: cursor)
      {
        cursor = text.index(after: close)
      }
      return (end: cursor, committed: committed)
    }

    private mutating func closing(for openerIndex: String.Index) -> String.Index? {
      if closingIndex == nil { closingIndex = Self.buildClosingIndex(in: text) }
      return closingIndex?[openerIndex]
    }

    private static func buildClosingIndex(in text: String) -> [String.Index: String.Index] {
      var stacks: [Character: [String.Index]] = [:]
      var map: [String.Index: String.Index] = [:]
      var index = text.startIndex
      while index < text.endIndex {
        let character = text[index]
        if character == "\n" || character == "\r" {
          stacks.removeAll(keepingCapacity: true)
        } else if let closer = pairedClosers[character] {
          if closer == character, let opener = stacks[character]?.popLast() {
            map[opener] = index
          } else {
            stacks[closer, default: []].append(index)
          }
        } else if let opener = stacks[character]?.popLast() {
          map[opener] = index
        }
        index = text.index(after: index)
      }
      return map
    }

    private func scanASCIIContinuation(from start: String.Index) -> String.Index? {
      var cursor = start
      var depths = ASCIIBracketDepths()
      while cursor < text.endIndex, !linkStarts.contains(cursor) {
        let character = text[cursor]
        guard character.isASCII, !character.isWhitespace,
          !Self.asciiTerminators.contains(character),
          depths.advance(character)
        else { break }
        cursor = text.index(after: cursor)
      }
      let trimmed = LinkDetector.trimmingTrailingPunctuation(text[start..<cursor])
      return trimmed.isEmpty ? nil : trimmed.endIndex
    }

    private func scanUnclosedFragmentEnd(from start: String.Index) -> String.Index {
      var cursor = text.index(after: start)
      while cursor < text.endIndex, !linkStarts.contains(cursor) {
        let character = text[cursor]
        if character.isWhitespace || Self.asciiTerminators.contains(character)
          || Self.clauseTerminators.contains(character)
        {
          break
        }
        cursor = text.index(after: cursor)
      }
      return cursor
    }

    private static func scanNonASCIISegment(
      in text: String, from start: String.Index
    ) -> String.Index? {
      var cursor = start
      while cursor < text.endIndex {
        let character = text[cursor]
        guard !character.isASCII, !character.isWhitespace,
          pairedClosers[character] == nil, !clauseTerminators.contains(character)
        else { break }
        cursor = text.index(after: cursor)
      }
      guard cursor > start, cursor < text.endIndex else { return nil }
      let next = text[cursor]
      guard next == "/" || pairedClosers[next] != nil else { return nil }
      return cursor
    }
  }
}
