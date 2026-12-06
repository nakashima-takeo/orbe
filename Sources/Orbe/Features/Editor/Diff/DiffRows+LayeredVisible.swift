import Foundation
import OrbeEditorCore

/// 3 層差分の可視行（`HEAD`・`index` の構文色付け優先範囲）。
extension DiffRows {
  /// 3 層インラインで、新しい側の面に見えている `HEAD` の行の範囲の列。
  static func layeredOldLines(
    from top: LineRow, runs: [ClosedRange<Int>], count: Int, _ segments: [DiffLayers.Segment]
  ) -> [ClosedRange<Int>] {
    let count = max(0, count)
    let map = LayeredMap(segments: segments, side: false)
    guard !runs.isEmpty else {
      let start = map.anchor(at: top).line
      return [start...(start + count)]
    }
    return runs.enumerated().map { index, run in
      let head = index == 0 && top.line >= run.lowerBound ? top : LineRow(line: run.lowerBound)
      let start = map.anchor(at: head).line
      let end = map.anchor(at: LineRow(line: run.upperBound + 1)).line
      return start...max(start, min(end, start + count))
    }
  }

  /// 3 層表示（並列・インライン共通）で、新しい側の面に見えている重なりブロックの `index` 行の範囲の列。
  static func layeredIndexLines(
    from top: LineRow, runs: [ClosedRange<Int>], count: Int, _ segments: [DiffLayers.Segment],
    side: Bool
  ) -> [ClosedRange<Int>] {
    LayeredMap(segments: segments, side: side).indexLines(from: top, runs: runs, count: count)
  }
}

extension DiffRows.LayeredMap {
  func indexLines(from top: LineRow, runs: [ClosedRange<Int>], count: Int) -> [ClosedRange<Int>] {
    guard !segments.isEmpty else { return [] }
    let limit = max(1, count)
    if runs.isEmpty, top.offset < 0 {
      return visibleIndexLinesAtBoundary(top, limit: limit)
    }
    let visibleRuns = runs.isEmpty ? [top.line...top.line] : runs
    var ranges: [ClosedRange<Int>] = []
    for run in visibleRuns {
      for seg in segments[firstWorktreeSegment(endingAtOrAfter: run.lowerBound)...] {
        if seg.worktree.lowerBound > run.upperBound + 1 { break }
        guard case .overlap = seg.kind, !seg.index.isEmpty else { continue }
        let full = seg.index.lowerBound...(seg.index.upperBound - 1)
        if ranges.last != full { ranges.append(full) }
      }
    }
    return ranges
  }

  /// 差し込み行だけが見えている境（`runs.isEmpty && top.offset < 0`）から、上段・下段それぞれの実 `index` 行範囲を写す。
  private func visibleIndexLinesAtBoundary(_ top: LineRow, limit: Int) -> [ClosedRange<Int>] {
    let boundary = top.line
    let total = boundaryInsertedTotal(at: boundary)
    guard total > 0 else { return [] }
    let viewStart = max(0, total + max(top.offset, -total))
    let viewEnd = min(total, viewStart + limit + 1)
    var before = 0
    var ranges: [ClosedRange<Int>] = []
    for seg in segments[firstWorktreeSegment(endingAtOrAfter: boundary)...] {
      if seg.worktree.lowerBound > boundary { break }
      let segCount = segmentInsertedCount(seg, at: boundary)
      defer { before += segCount }
      guard segCount > 0, case .overlap = seg.kind, !seg.index.isEmpty else { continue }
      let visible = max(0, viewStart - before)..<min(segCount, viewEnd - before)
      guard !visible.isEmpty else { continue }
      appendVisibleIndexRanges(seg, at: boundary, visible: visible, to: &ranges)
    }
    return ranges
  }

  private func appendVisibleIndexRanges(
    _ seg: DiffLayers.Segment, at boundary: Int, visible: Range<Int>,
    to ranges: inout [ClosedRange<Int>]
  ) {
    guard case .overlap(let sHunks, let uHunks) = seg.kind else { return }
    func emit(cursor: Int, indexLines: Range<Int>) {
      let start = max(visible.lowerBound, cursor)
      let end = min(visible.upperBound, cursor + indexLines.count)
      guard start < end else { return }
      let lo = indexLines.lowerBound + (start - cursor)
      let hi = indexLines.lowerBound + (end - cursor) - 1
      if let last = ranges.last, last.lowerBound <= hi + 1, lo <= last.upperBound + 1 {
        ranges[ranges.count - 1] = min(last.lowerBound, lo)...max(last.upperBound, hi)
      } else {
        ranges.append(lo...hi)
      }
    }
    var cursor = 0
    if boundary == seg.worktree.lowerBound {
      var (hPos, iPos) = (seg.head.lowerBound, seg.index.lowerBound)
      for hunk in sHunks {
        let gap = hunk.oldLines.lowerBound - hPos
        if side, gap > 0 { emit(cursor: cursor, indexLines: iPos..<(iPos + gap)) }
        cursor += gap
        emit(cursor: side ? cursor : cursor + hunk.oldLines.count, indexLines: hunk.newLines)
        cursor += stagedHunkRows(hunk)
        (hPos, iPos) = (hunk.oldLines.upperBound, hunk.newLines.upperBound)
      }
      let tail = seg.head.upperBound - hPos
      if side, tail > 0 { emit(cursor: cursor, indexLines: iPos..<(iPos + tail)) }
      cursor += tail
    }
    for hunk in uHunks {
      if side {
        let pads = hunk.oldLines.count - hunk.newLines.count
        if hunk.newLines.upperBound == boundary, pads > 0 {
          emit(
            cursor: cursor,
            indexLines: (hunk.oldLines.lowerBound + hunk.newLines.count)..<hunk.oldLines.upperBound)
          cursor += pads
        }
      } else if hunk.newLines.lowerBound == boundary, !hunk.oldLines.isEmpty {
        emit(cursor: cursor, indexLines: hunk.oldLines)
        cursor += hunk.oldLines.count
      }
    }
  }
}
