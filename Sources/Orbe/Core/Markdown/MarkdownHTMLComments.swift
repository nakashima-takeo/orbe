import Foundation

/// Markdown 内の HTML ブロック・HTML インラインから HTML コメント（`<!--` 〜 `-->`）を除去する純関数。
enum MarkdownHTMLComments {
  /// HTML コメント（閉じていなければ末尾まで）を除いた文字列を返す。
  /// コメントを除いて空白だけになった行は行ごと除く。
  static func strip(_ html: String) -> String {
    var lines: [String] = []
    var line = ""
    var lineHadComment = false
    func finishLine() {
      if !lineHadComment || !line.allSatisfy(\.isWhitespace) { lines.append(line) }
      line = ""
      lineHadComment = false
    }
    var rest = html[...]
    while true {
      let open = rest.range(of: "<!--")
      let text = rest[..<(open?.lowerBound ?? rest.endIndex)]
      for (index, piece) in text.split(separator: "\n", omittingEmptySubsequences: false)
        .enumerated()
      {
        if index > 0 { finishLine() }
        line += piece
      }
      guard let open else { break }
      lineHadComment = true
      rest = rest[open.upperBound...].range(of: "-->").map { rest[$0.upperBound...] } ?? ""
    }
    finishLine()
    return lines.joined(separator: "\n")
  }
}
