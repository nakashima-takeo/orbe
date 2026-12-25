import Foundation
import OrbeEditorCore

/// 本文中のリンク。
enum HarnessMarkdownLink: Sendable, Equatable {
  case web(URL)
  /// 実在を確かめるまで押せない、ローカルパスの候補。
  case localPath(HarnessLocalPathReference)

  /// Markdown リンクのリンク先。明示のリンクなので、パスの形は問わない。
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

  /// インラインコード。全体を 1 つのパスとして読む。
  static func inlineCode(_ code: String) -> HarnessMarkdownLink? {
    if code.hasPrefix(filePrefix) {
      return URL(string: code).flatMap(fileURLReference).map(Self.localPath)
    }
    return pathReference(code).map(Self.localPath)
  }

  /// `text` の中のリンクと、その UTF-16 の範囲（昇順）。
  /// `continuesBefore` / `continuesAfter` は、同じ行の中で別のノード（コード・HTML・太字など）が続くか。
  static func matches(
    in text: String, continuesBefore: Bool, continuesAfter: Bool
  ) -> [(range: NSRange, link: HarnessMarkdownLink)] {
    let scanner = PathScanner(
      text: text, continuesBefore: continuesBefore, continuesAfter: continuesAfter)
    guard LinkDetector.mayContainLinks(text.utf16) else {
      return scanner.matches(in: text.startIndex..<text.endIndex)
    }
    var result: [(range: NSRange, link: HarnessMarkdownLink)] = []
    var location = text.startIndex
    for url in LinkDetector.links(in: text, schemes: .all) {
      guard let range = Range(url.range, in: text) else { continue }
      result += scanner.matches(in: location..<range.lowerBound)
      if let link = detectedURL(url.raw) { result.append((url.range, link)) }
      location = range.upperBound
    }
    return result + scanner.matches(in: location..<text.endIndex)
  }

  /// 生成中の末尾で、候補の後ろの文字列が `following` のとき、続きが届くと候補が伸びうるか。
  static func mayGrow(before following: String) -> Bool {
    LinkDetector.trimmingTrailingPunctuation(following[...]).isEmpty
  }

  // MARK: - 共通の規則

  private static let filePrefix = "file://"

  private static func detectedURL(_ raw: String) -> HarnessMarkdownLink? {
    if raw.hasPrefix(filePrefix) {
      return URL(string: raw).flatMap(fileURLReference).map(Self.localPath)
    }
    return UntrustedLink(raw, localHosts: []).webURL.map(Self.web)
  }

  /// Markdown のリンク先に書かれたパス。最後の `#` の後ろは、行指定でなければパスから外し、Markdown のファイルなら見出しとして
  /// 読む。後ろが空か、`/`・`.` を含むときは、`C#/a.cs` や `C#.md` のような名前の一部として残す。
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

  /// このマシンを指し、query を持たない `file:` URL のパス。フラグメントは行指定だけを受ける。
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

  /// 数字や記号でない文字を含み、`/` か `.` か行指定を持つ文字列だけをパスとして読む。時刻や比率を実在確認に回さない。
  /// 1 階層だけの絶対パスは読まない。
  private static func pathReference(_ text: String) -> HarnessLocalPathReference? {
    guard let reference = HarnessLocalPathReference.parse(text),
      reference.position != nil || reference.path.contains(where: { $0 == "/" || $0 == "." }),
      reference.path.contains(where: \.isLetter), !isRootLevel(reference.path)
    else { return nil }
    return safe(reference)
  }

  /// `/users` のような 1 階層だけの絶対パスか。Web API のパスと見分けられず、大文字と小文字を区別しないファイルシステムでは `/Users` として実在する。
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

  // MARK: - 地の文

  /// 地の文から ASCII のパスを切り出す。語の間に空白の無い和文では、パスに含まれる日本語の文字と地の文を見分けられない。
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
    ) -> [(range: NSRange, link: HarnessMarkdownLink)] {
      text[range].split(whereSeparator: Self.isSeparator).compactMap { token in
        let fragment = LinkDetector.trimmingTrailingPunctuation(
          token.drop(while: Self.leadingPunctuation.contains))
        guard isWhole(fragment), let reference = pathReference(String(fragment)) else {
          return nil
        }
        return (
          NSRange(fragment.startIndex..<fragment.endIndex, in: text), .localPath(reference)
        )
      }
    }

    private static func isSeparator(_ character: Character) -> Bool {
      !character.isASCII || character.isWhitespace || separators.contains(character)
    }

    /// 日本語の文字や別のノードで切れたパスの残りでないか。`docs/設計.md` の `docs/` と `.md` は、書かれたものと違う場所を指す。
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
      // 文末の 1 文字は区切りとみなす。`docs/...` は省略なので、2 文字以上続くものは含めない。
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
