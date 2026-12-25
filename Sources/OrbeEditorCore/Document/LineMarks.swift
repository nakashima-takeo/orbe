import Foundation

public struct LineMarks: Equatable, Sendable {
  public enum Kind: Equatable, Sendable {
    case added
    case modified
  }

  public struct Bar: Equatable, Sendable {
    public let rows: ClosedRange<Int>
    public let kind: Kind
  }

  public let bars: [Bar]
  public let deletions: [Int]

  public static let empty = LineMarks(bars: [], deletions: [])

  public var isEmpty: Bool { bars.isEmpty && deletions.isEmpty }

  init(bars: [Bar], deletions: [Int]) {
    self.bars = bars
    self.deletions = deletions
  }

  init(hunks: [LineHunk]) {
    var bars: [Bar] = []
    var deletions: [Int] = []
    for hunk in hunks {
      let rows = hunk.newLines
      guard !rows.isEmpty else {
        deletions.append(rows.lowerBound)
        continue
      }
      bars.append(
        Bar(
          rows: rows.lowerBound...(rows.upperBound - 1),
          kind: hunk.oldCount == 0 ? .added : .modified))
    }
    self.init(bars: bars, deletions: deletions)
  }
}
