@testable import Orbe

extension DiffLineRange {
  static func at(_ version: DiffRows.Version, _ line: Int) -> DiffLineRange {
    DiffLineRange(start: nil, end: DiffLine(version: version, line: line))
  }
}

extension GitHubLineRange {
  static func at(_ side: GitHubDiffSide, _ line: Int) -> GitHubLineRange {
    GitHubLineRange(start: nil, end: GitHubLine(side: side, line: line))
  }
}
