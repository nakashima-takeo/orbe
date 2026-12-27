import Foundation
import OrbeEditorCore

enum HarnessMarkdownLink: Sendable, Equatable {
  case web(URL)
  case localPath(HarnessLocalPathReference)

  static func destination(_ text: String) -> HarnessMarkdownLink? {
    if let url = UntrustedLink(text, localHosts: []).webURL { return .web(url) }
    if let url = UntrustedLink.parseURL(text), url.scheme?.lowercased() == "file" {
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
      return UntrustedLink.parseURL(code).flatMap(fileURLReference).map(Self.localPath)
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
    var result: [(range: Range<String.Index>, link: HarnessMarkdownLink)] = []
    var location = text.startIndex
    for url in LinkDetector.links(in: text, schemes: Self.detectedSchemes) {
      guard let range = Range(url.range, in: text) else { continue }
      result += scanner.matches(in: location..<range.lowerBound)
      if let link = detectedURL(url.raw) { result.append((range, link)) }
      location = range.upperBound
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
      return UntrustedLink.parseURL(raw).flatMap(fileURLReference).map(Self.localPath)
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
    let encodedPath = url.path(percentEncoded: true)
    guard ["", "localhost"].contains((url.host ?? "").lowercased()),
      url.query(percentEncoded: true) == nil,
      !containsPercentEncodedNUL(encodedPath)
    else { return nil }
    if let fragment = url.fragment(percentEncoded: true) {
      let path = decodedFileURLPath(url)
      guard !path.isEmpty, let lines = UntrustedLink.LineTarget.parse(fragment) else { return nil }
      return safe(HarnessLocalPathReference(path: path, position: .pointed(.file(lines))))
    }
    if let split = HarnessLocalPathReference.splitColonSuffix(encodedPath) {
      guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
        return nil
      }
      components.percentEncodedPath = split.path
      guard let strippedURL = components.url else { return nil }
      let path = decodedFileURLPath(strippedURL)
      guard !path.isEmpty else { return nil }
      return safe(HarnessLocalPathReference(path: path, position: .pointed(.file(split.lines))))
    }
    let path = decodedFileURLPath(url)
    guard !path.isEmpty else { return nil }
    return safe(HarnessLocalPathReference(path: path, position: nil))
  }

  private static func containsPercentEncodedNUL(_ encodedPath: String) -> Bool {
    let bytes = Array(encodedPath.utf8)
    var index = 0
    while index < bytes.count {
      if bytes[index] == 0x25, index + 2 < bytes.count,
        isASCIIHex(bytes[index + 1]), isASCIIHex(bytes[index + 2])
      {
        if bytes[index + 1] == 0x30, bytes[index + 2] == 0x30 { return true }
        index += 3
      } else {
        index += 1
      }
    }
    return false
  }

  private static func isASCIIHex(_ byte: UInt8) -> Bool {
    (byte >= 0x30 && byte <= 0x39)
      || (byte >= 0x41 && byte <= 0x46)
      || (byte >= 0x61 && byte <= 0x66)
  }

  private static func decodedFileURLPath(_ url: URL) -> String {
    let path = url.path
    guard !path.isEmpty else { return "" }
    return url.hasDirectoryPath && !path.hasSuffix("/") ? path + "/" : path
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
