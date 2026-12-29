import Foundation
import OrbeEditorCore

enum DiffFolds {
  static let context = 3
  static let minimum = 3

  struct Fold: Equatable {
    let old: Range<Int>
    let new: Range<Int>
  }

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

  private static func add(_ piece: Range<Int>, offset: Int, into folds: inout [Fold]) {
    guard piece.count >= minimum else { return }
    folds.append(
      Fold(old: piece, new: (piece.lowerBound - offset)..<(piece.upperBound - offset)))
  }

  private struct Excluded {
    var old: ArraySlice<Range<Int>>
    var new: ArraySlice<Range<Int>>

    mutating func cuts(in lines: Range<Int>, offset: Int) -> [Range<Int>] {
      var cuts: [Range<Int>] = []
      Self.take(&old, in: lines, shift: 0, into: &cuts)
      Self.take(
        &new, in: (lines.lowerBound - offset)..<(lines.upperBound - offset), shift: offset,
        into: &cuts)
      cuts.sort { $0.lowerBound < $1.lowerBound }
      return cuts
    }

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
