import Foundation

/// 読み取り・編集ツールの題名（`Read <パス> (10 - 50)`・`Read file '<パス>'` など）が指すパスと行指定。
enum HarnessToolTitlePath {
  private static let verbs = ["Read ", "Write ", "Edit ", "View Image "]

  static func reference(kind: String?, title: String) -> HarnessLocalPathReference? {
    guard let kind = kind?.lowercased(), kind == "read" || kind == "edit" else { return nil }
    let (rest, lines) = splitLineSuffix(title)
    let path = quotedTail(of: rest) ?? withoutVerb(rest)
    guard let lines else { return .parse(path) }
    return path.isEmpty ? nil : HarnessLocalPathReference(path: path, lines: lines)
  }

  private static func splitLineSuffix(
    _ title: String
  ) -> (rest: String, lines: UntrustedLink.LineTarget?) {
    if let match = title.wholeMatch(of: #/(.+) \((\d+) - (\d+)\)/#),
      let lines = HarnessLocalPathReference.lineTarget(from: match.2, to: match.3)
    {
      return (String(match.1), lines)
    }
    if let match = title.wholeMatch(of: #/(.+) \(from line (\d+)\)/#),
      let lines = HarnessLocalPathReference.lineTarget(from: match.2, to: nil)
    {
      return (String(match.1), lines)
    }
    return (title, nil)
  }

  /// 末尾が `'…'` か `` `…` `` のとき、その中身。
  private static func quotedTail(of text: String) -> String? {
    guard let match = text.wholeMatch(of: #/(?:.*? )??(?:'(.+)'|`(.+)`)/#) else { return nil }
    return (match.1 ?? match.2).map { String($0) }
  }

  private static func withoutVerb(_ text: String) -> String {
    guard let verb = verbs.first(where: text.hasPrefix) else { return text }
    return String(text.dropFirst(verb.count))
  }
}
