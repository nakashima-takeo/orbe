import Foundation
import OrbeEditorCore

/// 3 層並び（行の対応と並列/インラインの別 `side`）に対する座標変換と可視範囲計算の共通基盤。位置は、並列なら小区間、インラインなら
/// 小区間を対で割った列で数える（対の行は 1 行になる）。
extension DiffRows {
  struct LayeredMap {
    let segments: [DiffLayers.Segment]
    let side: Bool

    init(_ layers: LayeredCorrespondence, side: Bool) {
      segments = side ? layers.segments : layers.remainders
      self.side = side
    }

    func firstSegment(
      endingAtOrAfter line: Int, upperBound: (DiffLayers.Segment) -> Int
    ) -> Int {
      var (low, high) = (0, segments.count)
      while low < high {
        let mid = (low + high) / 2
        if upperBound(segments[mid]) < line { low = mid + 1 } else { high = mid }
      }
      return low
    }

    func firstWorktreeSegment(endingAtOrAfter line: Int) -> Int {
      firstSegment(endingAtOrAfter: line, upperBound: \.worktree.upperBound)
    }

    func boundaryInsertedTotal(at boundary: Int) -> Int {
      boundarySpan(at: boundary, segIndex: segments.count).total
    }

    func boundarySpan(at boundary: Int, segIndex: Int) -> (before: Int, total: Int) {
      var (before, total) = (0, 0)
      for i in firstWorktreeSegment(endingAtOrAfter: boundary)..<segments.count {
        let seg = segments[i]
        if seg.worktree.lowerBound > boundary { break }
        let count = segmentInsertedCount(seg, at: boundary)
        if i < segIndex { before += count }
        total += count
      }
      return (before, total)
    }

    func segmentInsertedCount(_ seg: DiffLayers.Segment, at boundary: Int) -> Int {
      switch seg.kind {
      case .staged, .unstaged:
        if side {
          return boundary == seg.worktree.upperBound
            ? max(0, seg.head.count - seg.worktree.count) : 0
        }
        return boundary == seg.worktree.lowerBound ? seg.head.count : 0
      case .overlap(let sHunks, let uHunks):
        var count =
          boundary == seg.worktree.lowerBound ? stagedInsertedCount(in: seg, staged: sHunks) : 0
        count += unstagedInsertedCount(in: uHunks, at: boundary)
        return count
      }
    }

    func unstagedBoundary(of hunk: LineHunk) -> Int {
      side ? hunk.newLines.upperBound : hunk.newLines.lowerBound
    }

    func unstagedInsertedCount(of hunk: LineHunk) -> Int {
      side ? max(0, hunk.oldLines.count - hunk.newLines.count) : hunk.oldLines.count
    }

    func unstagedInsertedCount(in uHunks: [LineHunk], at boundary: Int) -> Int {
      var (low, high) = (0, uHunks.count)
      while low < high {
        let mid = (low + high) / 2
        if unstagedBoundary(of: uHunks[mid]) < boundary { low = mid + 1 } else { high = mid }
      }
      var count = 0
      var index = low
      while index < uHunks.count, unstagedBoundary(of: uHunks[index]) == boundary {
        count += unstagedInsertedCount(of: uHunks[index])
        index += 1
      }
      return count
    }

    func stagedInsertedCount(in seg: DiffLayers.Segment, staged sHunks: [LineHunk]) -> Int {
      var (count, hPos) = (0, seg.head.lowerBound)
      for hunk in sHunks {
        count += (hunk.oldLines.lowerBound - hPos) + stagedHunkRows(hunk)
        hPos = hunk.oldLines.upperBound
      }
      return count + (seg.head.upperBound - hPos)
    }

    func stagedHunkRows(_ hunk: LineHunk) -> Int {
      side
        ? max(hunk.oldLines.count, hunk.newLines.count)
        : hunk.oldLines.count + hunk.newLines.count
    }
  }
}
