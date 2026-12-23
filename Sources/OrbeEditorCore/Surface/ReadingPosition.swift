import Foundation

/// 読んでいた所——画面の上端に見えていた字の位置（UTF-16）と、その字の段から何段下か。幅や見せ方が違う表示の間で、同じ所を
/// 受け渡す。`rows` は、負なら字の行の前の差し込みの中、正なら字の行の下端の字の無い段。最終行の後の差し込みの中なら、
/// `offset` は本文の長さ + 1。
public struct ReadingPosition: Hashable, Sendable {
  public let offset: Int
  public let rows: Int

  public init(offset: Int, rows: Int = 0) {
    self.offset = offset
    self.rows = rows
  }

  /// 本文が `old` から `new` に変わった後の、同じ所。行差分で同じ行を引き当て、行が変わっていれば、行の前後の変わっていない字に
  /// 合わせる。行ごと消えていれば、消えた所の次の行の頭。
  public func moved(from old: TextRope, to new: TextRope) -> ReadingPosition {
    guard offset <= old.length else { return ReadingPosition(offset: new.length + 1, rows: rows) }
    let point = old.point(at: offset)
    var shift = 0
    // main で求めるので、上限を、裏で求める diff より小さくする。
    for hunk in LineDiff.hunks(old: old, new: new, limit: .edits(1_000)) {
      guard point.row >= hunk.oldLines.lowerBound else { break }
      if hunk.oldLines.contains(point.row) {
        return moved(point, within: hunk, from: old, to: new)
      }
      shift = hunk.newLines.upperBound - hunk.oldLines.upperBound
    }
    return ReadingPosition(offset: new.lineStart(point.row + shift) + point.column, rows: rows)
  }

  /// 変わった区間 `hunk` の中の位置 `point` の行を、新しい側の同じ順番の行に対応させる。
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
