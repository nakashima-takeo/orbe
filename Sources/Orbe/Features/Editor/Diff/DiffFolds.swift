import Foundation
import OrbeEditorCore

/// 行差分から、diff の面で畳む未変更行の区間を導く純関数。畳みは状態として持たず、行差分・両側の大きさ・利用者が開いた
/// 区間・畳まない行から毎回導く。
///
/// 未変更の区間（隣り合う変更の間・先頭の変更より前・最後の変更より後）から、変更に接する側の `context` 行を残し（ファイルの
/// 端に接する側は残さない）、開いた行と畳まない行を除いた各片のうち `minimum` 行以上を畳む——1〜2 行を畳んでも、代わりに
/// 置く帯（「未変更の N 行を表示」。1 行より高い）が場所を取るので場所は減らず、押す手間だけ増える。変更が無い・どちらかの
/// 版が無い差分は畳まない。
enum DiffFolds {
  /// 変更の上下に残す行の数。
  static let context = 3
  /// 畳む片の最小の行の数。
  static let minimum = 3

  /// 畳み 1 つ——古い側と新しい側の、同じ数の未変更行の半開区間。
  struct Fold: Equatable {
    let old: Range<Int>
    let new: Range<Int>
  }

  /// 両側（大きさ `old`・`new`）の行差分 `hunks` の畳み（昇順）。`opened` は利用者が開いた古い側の行、`kept` は畳まない
  /// 行（その側の版の行）。
  static func folds(
    _ hunks: [LineHunk], old: DiffRows.Side, new: DiffRows.Side, opened: IndexSet,
    kept: (old: IndexSet, new: IndexSet) = (IndexSet(), IndexSet())
  ) -> [Fold] {
    guard !hunks.isEmpty, !old.isAbsent, !new.isAbsent else { return [] }
    let excluding = (old: opened.union(kept.old), new: kept.new)
    var folds: [Fold] = []
    var next = (old: 0, new: 0)
    for (index, hunk) in hunks.enumerated() {
      let count = hunk.oldLines.lowerBound - next.old
      add(from: index == 0 ? 0 : context, to: count - context, of: next, excluding, into: &folds)
      next = (hunk.oldLines.upperBound, hunk.newLines.upperBound)
    }
    add(from: context, to: old.lines - next.old, of: next, excluding, into: &folds)
    return folds
  }

  /// 未変更の区間（古い側 `start.old`・新しい側 `start.new` から始まる）の中の位置 `lower..<upper` から、除く行
  /// `excluded`（その側の版の行）を除いた片を畳みに足す。
  private static func add(
    from lower: Int, to upper: Int, of start: (old: Int, new: Int),
    _ excluded: (old: IndexSet, new: IndexSet), into folds: inout [Fold]
  ) {
    guard upper - lower >= minimum else { return }
    var pieces = IndexSet(integersIn: (start.old + lower)..<(start.old + upper))
    pieces.subtract(excluded.old)
    let offset = start.old - start.new
    for lines in excluded.new.rangeView {
      pieces.remove(
        integersIn: max(0, lines.lowerBound + offset)..<max(0, lines.upperBound + offset))
    }
    for piece in pieces.rangeView where piece.count >= minimum {
      folds.append(Fold(old: piece, new: (piece.lowerBound - offset)..<(piece.upperBound - offset)))
    }
  }
}
