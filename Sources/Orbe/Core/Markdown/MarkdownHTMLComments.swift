import Foundation

enum MarkdownHTMLComments {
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
