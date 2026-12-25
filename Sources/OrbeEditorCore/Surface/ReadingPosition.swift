import Foundation

public struct ReadingPosition: Hashable, Sendable {
  public let offset: Int
  public let rows: Int

  public init(offset: Int, rows: Int = 0) {
    self.offset = offset
    self.rows = rows
  }

  public func moved(from old: TextRope, to new: TextRope) -> ReadingPosition {
    guard offset <= old.length else { return ReadingPosition(offset: new.length + 1, rows: rows) }
    let point = old.point(at: offset)
    var shift = 0
    for hunk in LineDiff.hunks(old: old, new: new, limit: .edits(1_000)) {
      guard point.row >= hunk.oldLines.lowerBound else { break }
      if hunk.oldLines.contains(point.row) {
        return moved(point, within: hunk, from: old, to: new)
      }
      shift = hunk.newLines.upperBound - hunk.oldLines.upperBound
    }
    return ReadingPosition(offset: new.lineStart(point.row + shift) + point.column, rows: rows)
  }

  private func moved(
    _ point: TextPoint, within hunk: LineHunk, from old: TextRope, to new: TextRope
  ) -> ReadingPosition {
    let row = hunk.newLines.lowerBound + point.row - hunk.oldLines.lowerBound
    guard row < hunk.newLines.upperBound else {
      return ReadingPosition(
        offset: new.lineStart(min(hunk.newLines.upperBound, new.lineCount - 1)))
    }
    let before = old.units(in: old.contentRange(ofRow: point.row))
    let after = new.units(in: new.contentRange(ofRow: row))
    let prefix = zip(before, after).prefix { $0 == $1 }.count
    let column =
      point.column <= prefix
      ? point.column : max(prefix, after.count - (before.count - point.column))
    return ReadingPosition(offset: new.lineStart(row) + min(column, after.count), rows: rows)
  }
}
