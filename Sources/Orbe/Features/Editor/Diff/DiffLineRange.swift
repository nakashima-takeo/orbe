import Foundation

struct DiffLine: Hashable {
  let version: DiffRows.Version
  let line: Int
}

struct DiffLineRange: Hashable {
  let start: DiffLine?
  let end: DiffLine

  init(start: DiffLine?, end: DiffLine) {
    self.start = start == end ? nil : start
    self.end = end
  }

  var first: DiffLine { start ?? end }
}

extension DiffLineRange {
  init(_ lines: GitHubLineRange) {
    let line = { (line: GitHubLine) in
      DiffLine(version: line.side == .old ? .old : .new, line: line.line - 1)
    }
    self.init(start: lines.start.map(line), end: line(lines.end))
  }
}

extension GitHubLineRange {
  init(_ range: DiffLineRange) {
    let line = { (line: DiffLine) in
      GitHubLine(side: line.version == .old ? .old : .new, line: line.line + 1)
    }
    self.init(start: range.start.map(line), end: line(range.end))
  }
}
