import Foundation

/// 読み取り・編集ツールの題名（`Read <パス> (10 - 50)`・`Read file '<パス>'` など）が指すパスと、そのファイルの中の見せる所。
enum HarnessToolTitlePath {
  private static let verbs = ["Read ", "Write ", "Edit ", "View Image "]
  /// Codex のフォルダ一覧の題名。`'…'` は末尾の 1 要素へ縮めた表示名で、場所が決まらない。
  private static let folderListPrefix = "List files in "

  /// `開く ›` はファイルを開く操作で、人は行を選んでいないので、題名の行は Orbe が補った行にする。
  static func reference(kind: String?, title: String) -> HarnessLocalPathReference? {
    guard let kind = kind?.lowercased(), kind == "read" || kind == "edit",
      !title.hasPrefix(folderListPrefix)
    else { return nil }
    let (rest, firstLine) = splitReadRange(title)
    var (path, lines) = (quotedTail(of: rest) ?? withoutVerb(rest), firstLine)
    guard !path.isEmpty else { return nil }
    if lines == nil { (path, lines) = HarnessLocalPathReference.split(path) }
    return HarnessLocalPathReference(path: path, position: lines.map { .suggested(.file($0)) })
  }

  /// 末尾の読み取り範囲 ` (10 - 50)`・` (from line 10)` を外し、先頭の行を返す。範囲はエージェントが一度に読んだ量で、
  /// 箇所を示すものではない。
  private static func splitReadRange(
    _ title: String
  ) -> (rest: String, firstLine: UntrustedLink.LineTarget?) {
    guard title.last == ")", let open = title.lastIndex(of: "("), open > title.startIndex else {
      return (title, nil)
    }
    let space = title.index(before: open)
    guard title[space] == " ", space > title.startIndex else { return (title, nil) }
    let words = title[title.index(after: open)...].dropLast()
      .split(separator: " ", omittingEmptySubsequences: false)
    guard words.count == 3 else { return (title, nil) }
    let start: Substring
    if words[1] == "-", HarnessLocalPathReference.lineTarget(from: words[0], to: words[2]) != nil {
      start = words[0]
    } else if words[0] == "from", words[1] == "line" {
      start = words[2]
    } else {
      return (title, nil)
    }
    guard let line = HarnessLocalPathReference.lineTarget(from: start, to: nil) else {
      return (title, nil)
    }
    return (String(title[..<space]), line)
  }

  /// 末尾が `'…'` か `` `…` `` のとき、その中身。開き引用符は、先頭か空白の直後にある最初の同じ引用符。
  private static func quotedTail(of text: String) -> String? {
    guard let quote = text.last, quote == "'" || quote == "`" else { return nil }
    let end = text.index(before: text.endIndex)
    var previous: Character = " "
    for index in text[..<end].indices {
      if text[index] == quote, previous == " " {
        let start = text.index(after: index)
        return start < end ? String(text[start..<end]) : nil
      }
      previous = text[index]
    }
    return nil
  }

  private static func withoutVerb(_ text: String) -> String {
    guard let verb = verbs.first(where: text.hasPrefix) else { return text }
    return String(text.dropFirst(verb.count))
  }
}
