import Foundation
import OrbeEditorCore

/// 3 層差分の可視行（`HEAD`・`index` の色付け優先）と、錨・行座標の相互変換。
extension DiffRows {
  /// 3 層インラインで、新しい側の面に見えている `HEAD` の行の範囲の列。
  static func layeredOldLines(
    from top: LineRow, runs: [ClosedRange<Int>], count: Int, _ segments: [DiffLayers.Segment]
  ) -> [ClosedRange<Int>] {
    let count = max(0, count)
    guard !runs.isEmpty else {
      let start = layeredAnchor(at: top, segments, side: false).line
      return [start...(start + count)]
    }
    return runs.enumerated().map { index, run in
      let head = index == 0 && top.line >= run.lowerBound ? top : LineRow(line: run.lowerBound)
      let start = layeredAnchor(at: head, segments, side: false).line
      let end = layeredAnchor(at: LineRow(line: run.upperBound + 1), segments, side: false).line
      return start...max(start, min(end, start + count))
    }
  }

  /// 3 層表示（並列・インライン共通）で、新しい側の面に見えている重なりブロックの `index` 行の範囲の列。
  /// 二分探索で可視 `worktree` 区間に掛かる重なり区間だけを引く。
  static func layeredIndexLines(
    from top: LineRow, runs: [ClosedRange<Int>], count: Int, _ segments: [DiffLayers.Segment],
    side: Bool
  ) -> [ClosedRange<Int>] {
    guard !segments.isEmpty else { return [] }
    let limit = max(1, count)
    let visibleRuns = runs.isEmpty ? [top.line...top.line] : runs
    var ranges: [ClosedRange<Int>] = []
    for run in visibleRuns {
      let startIndex = firstSegment(endingAtOrAfter: run.lowerBound, in: segments)
      for seg in segments[startIndex...] {
        if seg.worktree.lowerBound > run.upperBound + 1 { break }
        guard case .overlap = seg.kind, !seg.index.isEmpty else { continue }
        let full = seg.index.lowerBound...(seg.index.upperBound - 1)
        if seg.index.count > limit * 2, runs.isEmpty, top.line == seg.worktree.lowerBound,
          top.offset < 0
        {
          let total = boundaryInsertedTotal(at: top.line, in: segments, side: side)
          let offset = max(0, total + top.offset)
          let clamped = min(seg.index.upperBound - 1, seg.index.lowerBound + offset)
          ranges.append(clamped...min(seg.index.upperBound - 1, clamped + limit))
        } else if ranges.last != full {
          ranges.append(full)
        }
      }
    }
    return ranges
  }

  /// 3 層並び（`side` なら並列の右、そうでなければインライン）の新しい側の面の位置 `top` を `HEAD` 側の錨に直す。
  static func layeredAnchor(
    at top: LineRow, _ segments: [DiffLayers.Segment], side: Bool
  ) -> Anchor {
    if top.offset < 0,
      let anchored = anchorInBoundary(top, segments: segments, side: side)
    {
      return anchored
    }
    var shift = 0
    for seg in segments {
      if top.line < seg.worktree.lowerBound { break }
      if top.line < seg.worktree.upperBound {
        return anchorInWorktree(line: top.line, segment: top.segment, of: seg, side: side)
      }
      shift = seg.head.upperBound - seg.worktree.upperBound
    }
    let line = top.line + shift
    return Anchor(line: max(0, line), added: 0, segment: line >= 0 ? top.segment : 0)
  }

  /// `HEAD` 側の錨 `anchor` を 3 層並びの新しい側の面の位置に戻す（`layeredAnchor` の逆）。
  static func layeredLineRow(
    of anchor: Anchor, _ segments: [DiffLayers.Segment], side: Bool
  ) -> LineRow {
    let segment = anchor.segment
    var shift = 0
    for (segIndex, seg) in segments.enumerated() {
      if anchor.line < seg.head.lowerBound { break }
      if anchor.line < seg.head.upperBound {
        return lineRowInHead(
          anchor.line, segment: segment, segIndex: segIndex, in: segments, side: side)
      }
      if anchor.line == seg.head.upperBound, anchor.added < 0, !seg.worktree.isEmpty {
        let first: Int =
          switch seg.kind {
          case .staged, .unstaged:
            side
              ? seg.worktree.lowerBound + min(seg.head.count, seg.worktree.count)
              : seg.worktree.lowerBound
          case .overlap:
            seg.worktree.lowerBound
          }
        let line = seg.worktree.upperBound + anchor.added
        return line >= first ? LineRow(line: line, segment: segment) : LineRow(line: first)
      }
      shift = seg.worktree.upperBound - seg.head.upperBound
    }
    let line = anchor.line + shift
    return line >= 0 ? LineRow(line: line, segment: segment) : LineRow(line: 0)
  }

  // MARK: - 内部ヘルパ

  private static func firstSegment(
    endingAtOrAfter line: Int, in segments: [DiffLayers.Segment]
  ) -> Int {
    var low = 0
    var high = segments.count
    while low < high {
      let mid = (low + high) / 2
      if segments[mid].worktree.upperBound < line { low = mid + 1 } else { high = mid }
    }
    return low
  }

  private static func anchorInWorktree(
    line: Int, segment: Int, of seg: DiffLayers.Segment, side: Bool
  ) -> Anchor {
    switch seg.kind {
    case .staged, .unstaged:
      if side {
        let row = line - seg.worktree.lowerBound
        return row < seg.head.count
          ? Anchor(line: seg.head.lowerBound + row, added: 0, segment: segment)
          : Anchor(line: seg.head.upperBound, added: row - seg.worktree.count, segment: segment)
      }
      return Anchor(
        line: seg.head.upperBound, added: line - seg.worktree.upperBound, segment: segment)
    case .overlap:
      return Anchor(
        line: seg.head.upperBound, added: line - seg.worktree.upperBound, segment: segment)
    }
  }

  private static func anchorInBoundary(
    _ top: LineRow, segments: [DiffLayers.Segment], side: Bool
  ) -> Anchor? {
    let boundary = top.line
    let total = boundaryInsertedTotal(at: boundary, in: segments, side: side)
    guard total > 0 else { return nil }
    let raw = total + top.offset
    let target = max(0, raw)
    let segment = raw >= 0 ? top.segment : 0
    var cursor = 0
    for seg in segments {
      if seg.worktree.lowerBound > boundary { break }
      if seg.worktree.upperBound < boundary { continue }
      let count = segmentInsertedCount(seg, at: boundary, side: side)
      guard count > 0 else { continue }
      if target < cursor + count {
        return anchorInSegmentBoundary(
          seg, at: boundary, index: target - cursor, segment: segment, side: side)
      }
      cursor += count
    }
    return nil
  }

  private static func lineRowInHead(
    _ headLine: Int, segment: Int, segIndex: Int, in segments: [DiffLayers.Segment], side: Bool
  ) -> LineRow {
    let seg = segments[segIndex]
    switch seg.kind {
    case .staged, .unstaged:
      let row = headLine - seg.head.lowerBound
      if side {
        if row < seg.worktree.count {
          return LineRow(line: seg.worktree.lowerBound + row, segment: segment)
        }
        let boundary = seg.worktree.upperBound
        let (before, total) = boundarySpan(
          at: boundary, segIndex: segIndex, in: segments, side: true)
        return LineRow(
          line: boundary, offset: before + (row - seg.worktree.count) - total, segment: segment)
      }
      let boundary = seg.worktree.lowerBound
      let (before, total) = boundarySpan(
        at: boundary, segIndex: segIndex, in: segments, side: false)
      return LineRow(line: boundary, offset: before + row - total, segment: segment)
    case .overlap(let sHunks, _):
      let boundary = seg.worktree.lowerBound
      let (before, total) = boundarySpan(at: boundary, segIndex: segIndex, in: segments, side: side)
      let idx = stagedOffset(ofHeadLine: headLine, in: seg, staged: sHunks, side: side)
      return LineRow(line: boundary, offset: before + idx - total, segment: segment)
    }
  }

  /// 境 `boundary` に置かれる全差し込み行数。
  private static func boundaryInsertedTotal(
    at boundary: Int, in segments: [DiffLayers.Segment], side: Bool
  ) -> Int {
    let start = firstSegment(endingAtOrAfter: boundary, in: segments)
    var total = 0
    for seg in segments[start...] {
      if seg.worktree.lowerBound > boundary { break }
      total += segmentInsertedCount(seg, at: boundary, side: side)
    }
    return total
  }

  /// 境 `boundary` 上で `segments[segIndex]` より前にある差し込み行数と、境全体の総数。
  private static func boundarySpan(
    at boundary: Int, segIndex: Int, in segments: [DiffLayers.Segment], side: Bool
  ) -> (before: Int, total: Int) {
    let start = firstSegment(endingAtOrAfter: boundary, in: segments)
    var before = 0
    var total = 0
    for i in start..<segments.count {
      let seg = segments[i]
      if seg.worktree.lowerBound > boundary { break }
      let count = segmentInsertedCount(seg, at: boundary, side: side)
      if i < segIndex { before += count }
      total += count
    }
    return (before, total)
  }

  /// 1 セグメント `seg` が境 `boundary` の新しい側の面に置く差し込み行の数。
  private static func segmentInsertedCount(
    _ seg: DiffLayers.Segment, at boundary: Int, side: Bool
  ) -> Int {
    switch seg.kind {
    case .staged, .unstaged:
      if side {
        return boundary == seg.worktree.upperBound ? max(0, seg.head.count - seg.worktree.count) : 0
      }
      return boundary == seg.worktree.lowerBound ? seg.head.count : 0
    case .overlap(let sHunks, let uHunks):
      var count = 0
      if boundary == seg.worktree.lowerBound {
        count += stagedInsertedCount(in: seg, staged: sHunks, side: side)
      }
      for hunk in uHunks {
        if side {
          if hunk.newLines.upperBound == boundary {
            count += max(0, hunk.oldLines.count - hunk.newLines.count)
          }
        } else if hunk.newLines.lowerBound == boundary {
          count += hunk.oldLines.count
        }
      }
      return count
    }
  }

  /// 重なりブロックの上段で新しい側の面の境 `seg.worktree.lowerBound` に置かれる差し込み行数。
  private static func stagedInsertedCount(
    in seg: DiffLayers.Segment, staged sHunks: [LineHunk], side: Bool
  ) -> Int {
    var count = 0
    var hPos = seg.head.lowerBound
    for hunk in sHunks {
      count += hunk.oldLines.lowerBound - hPos
      count +=
        side
        ? max(hunk.oldLines.count, hunk.newLines.count) : hunk.oldLines.count + hunk.newLines.count
      hPos = hunk.oldLines.upperBound
    }
    count += seg.head.upperBound - hPos
    return count
  }

  /// 重なりブロックの上段で `HEAD` 行 `headLine` が置かれる差し込み行の添字（上段先頭から 0 始まり）。
  private static func stagedOffset(
    ofHeadLine headLine: Int, in seg: DiffLayers.Segment, staged sHunks: [LineHunk], side: Bool
  ) -> Int {
    var cursor = 0
    var hPos = seg.head.lowerBound
    for hunk in sHunks {
      if headLine < hunk.oldLines.lowerBound { return cursor + (headLine - hPos) }
      cursor += hunk.oldLines.lowerBound - hPos
      if headLine < hunk.oldLines.upperBound {
        return cursor + (headLine - hunk.oldLines.lowerBound)
      }
      cursor +=
        side
        ? max(hunk.oldLines.count, hunk.newLines.count) : hunk.oldLines.count + hunk.newLines.count
      hPos = hunk.oldLines.upperBound
    }
    return cursor + (headLine - hPos)
  }

  /// 1 セグメントが境 `boundary` に置いた差し込み行の `index` 番目に対応する `HEAD` 錨。
  private static func anchorInSegmentBoundary(
    _ seg: DiffLayers.Segment, at boundary: Int, index: Int, segment: Int, side: Bool
  ) -> Anchor {
    switch seg.kind {
    case .staged, .unstaged:
      let base = side ? seg.head.lowerBound + seg.worktree.count : seg.head.lowerBound
      return Anchor(line: base + index, added: 0, segment: segment)
    case .overlap(let sHunks, _):
      if boundary == seg.worktree.lowerBound {
        let stagedTotal = stagedInsertedCount(in: seg, staged: sHunks, side: side)
        if index < stagedTotal {
          return anchorInStagedOverlap(
            index: index, segment: segment, in: seg, staged: sHunks, side: side)
        }
      }
      return Anchor(
        line: seg.head.upperBound, added: boundary - seg.worktree.upperBound, segment: segment)
    }
  }

  private static func anchorInStagedOverlap(
    index: Int, segment: Int, in seg: DiffLayers.Segment, staged sHunks: [LineHunk], side: Bool
  ) -> Anchor {
    var cursor = 0
    var hPos = seg.head.lowerBound
    for hunk in sHunks {
      let gap = hunk.oldLines.lowerBound - hPos
      if index < cursor + gap {
        return Anchor(line: hPos + (index - cursor), added: 0, segment: segment)
      }
      cursor += gap
      let hunkRows =
        side
        ? max(hunk.oldLines.count, hunk.newLines.count) : hunk.oldLines.count + hunk.newLines.count
      if index < cursor + hunkRows {
        let offset = index - cursor
        let line =
          offset < hunk.oldLines.count
          ? hunk.oldLines.lowerBound + offset : hunk.oldLines.upperBound
        return Anchor(line: line, added: 0, segment: segment)
      }
      cursor += hunkRows
      hPos = hunk.oldLines.upperBound
    }
    return Anchor(line: hPos + (index - cursor), added: 0, segment: segment)
  }
}
