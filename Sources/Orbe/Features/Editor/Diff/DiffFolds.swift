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
    var excluded = Excluded(
      old: Array(opened.union(kept.old).rangeView)[...], new: Array(kept.new.rangeView)[...])
    var folds: [Fold] = []
    var next = (old: 0, new: 0)
    for (index, hunk) in hunks.enumerated() {
      let count = hunk.oldLines.lowerBound - next.old
      add(from: index == 0 ? 0 : context, to: count - context, of: next, &excluded, into: &folds)
      next = (hunk.oldLines.upperBound, hunk.newLines.upperBound)
    }
    add(from: context, to: old.lines - next.old, of: next, &excluded, into: &folds)
    return folds
  }

  /// 未変更の区間（古い側 `start.old`・新しい側 `start.new` から始まる）の中の位置 `lower..<upper` から、畳まない行
  /// `excluded` を除いた片を畳みに足す。
  private static func add(
    from lower: Int, to upper: Int, of start: (old: Int, new: Int), _ excluded: inout Excluded,
    into folds: inout [Fold]
  ) {
    guard upper - lower >= minimum else { return }
    let lines = (start.old + lower)..<(start.old + upper)
    let offset = start.old - start.new
    var next = lines.lowerBound
    for cut in excluded.cuts(in: lines, offset: offset) {
      add(next..<max(next, cut.lowerBound), offset: offset, into: &folds)
      next = max(next, cut.upperBound)
    }
    add(next..<lines.upperBound, offset: offset, into: &folds)
  }

  /// 古い側の行の片 `piece`（新しい側の行は古い側から `offset` を引いた行）を、`minimum` 行以上なら畳みに足す。
  private static func add(_ piece: Range<Int>, offset: Int, into folds: inout [Fold]) {
    guard piece.count >= minimum else { return }
    folds.append(
      Fold(old: piece, new: (piece.lowerBound - offset)..<(piece.upperBound - offset)))
  }

  /// 畳まない行——古い側と新しい側それぞれの版について、行の範囲を昇順に並べた列。並びは打鍵のたびに導き直すので、
  /// 未変更の区間を前から順に問い、問うた所より前の範囲を読み捨てて進む（全体で範囲の数と区間の数に比例する仕事）。
  private struct Excluded {
    var old: ArraySlice<Range<Int>>
    var new: ArraySlice<Range<Int>>

    /// 古い側の行 `lines`（新しい側は古い側から `offset` を引いた行）に掛かる範囲を、古い側の行に直し、始まりの昇順に
    /// 並べた列。
    mutating func cuts(in lines: Range<Int>, offset: Int) -> [Range<Int>] {
      var cuts: [Range<Int>] = []
      Self.take(&old, in: lines, shift: 0, into: &cuts)
      Self.take(
        &new, in: (lines.lowerBound - offset)..<(lines.upperBound - offset), shift: offset,
        into: &cuts)
      cuts.sort { $0.lowerBound < $1.lowerBound }
      return cuts
    }

    /// `ranges` のうち `lines` に掛かる部分を `shift` だけずらして `cuts` に足す。`lines` より前で終わる範囲は読み捨てる。
    private static func take(
      _ ranges: inout ArraySlice<Range<Int>>, in lines: Range<Int>, shift: Int,
      into cuts: inout [Range<Int>]
    ) {
      while let first = ranges.first, first.upperBound <= lines.lowerBound { ranges.removeFirst() }
      for range in ranges {
        guard range.lowerBound < lines.upperBound else { break }
        let part = range.clamped(to: lines)
        cuts.append((part.lowerBound + shift)..<(part.upperBound + shift))
      }
    }
  }
}
