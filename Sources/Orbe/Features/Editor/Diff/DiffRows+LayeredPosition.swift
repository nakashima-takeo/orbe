import Foundation
import OrbeEditorCore

/// 3 層差分の錨・行座標の相互変換（`layeredAnchor` / `layeredLineRow`）。
extension DiffRows {
  /// 3 層並び（`side` なら並列の右、そうでなければインライン）の新しい側の面の位置 `top` を `HEAD` 側の錨に直す。
  static func layeredAnchor(
    at top: LineRow, _ segments: [DiffLayers.Segment], side: Bool
  ) -> Anchor {
    LayeredMap(segments: segments, side: side).anchor(at: top)
  }

  /// `HEAD` 側の錨 `anchor` を 3 層並びの新しい側の面の位置に戻す（`layeredAnchor` の逆）。
  static func layeredLineRow(
    of anchor: Anchor, _ segments: [DiffLayers.Segment], side: Bool
  ) -> LineRow {
    LayeredMap(segments: segments, side: side).lineRow(of: anchor)
  }

  /// 3 層並び（`segments` と並列/インラインの別 `side`）に対する座標変換と可視範囲計算の基盤。
  struct LayeredMap {
    let segments: [DiffLayers.Segment]
    let side: Bool

    func anchor(at top: LineRow) -> Anchor {
      if top.offset < 0, let anchored = anchorInBoundary(top) { return anchored }
      let start = firstWorktreeSegment(endingAtOrAfter: top.line)
      var shift =
        start > 0
        ? segments[start - 1].head.upperBound - segments[start - 1].worktree.upperBound : 0
      for seg in segments[start...] {
        if top.line < seg.worktree.lowerBound { break }
        if top.line < seg.worktree.upperBound {
          return anchorInWorktree(line: top.line, segment: top.segment, of: seg)
        }
        shift = seg.head.upperBound - seg.worktree.upperBound
      }
      let line = top.line + shift
      return Anchor(line: max(0, line), added: 0, segment: line >= 0 ? top.segment : 0)
    }

    func lineRow(of anchor: Anchor) -> LineRow {
      if anchor.added < 0 {
        let runs = extraRuns(beforeHead: anchor.line)
        let total = runs.reduce(0) { $0 + $1.count }
        if total > 0 {
          let raw = total + max(anchor.added, -total - 1)
          let target = max(0, raw)
          let seg = raw >= 0 ? anchor.segment : 0
          var cursor = 0
          for run in runs {
            if target < cursor + run.count {
              return run.lineRow(at: target - cursor, segment: seg)
            }
            cursor += run.count
          }
        }
      }
      let segment = anchor.added < 0 ? 0 : anchor.segment
      let start = firstSegment(endingAtOrAfter: anchor.line, upperBound: \.head.upperBound)
      var shift =
        start > 0
        ? segments[start - 1].worktree.upperBound - segments[start - 1].head.upperBound : 0
      for segIndex in start..<segments.count {
        let seg = segments[segIndex]
        if anchor.line < seg.head.lowerBound { break }
        if anchor.line < seg.head.upperBound {
          return lineRowInHead(anchor.line, segment: segment, segIndex: segIndex)
        }
        shift = seg.worktree.upperBound - seg.head.upperBound
      }
      let line = anchor.line + shift
      return line >= 0 ? LineRow(line: line, segment: segment) : LineRow(line: 0)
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

extension DiffRows.LayeredMap {
  /// `HEAD` 行の直前に並ぶ余剰行（文書行または境上の差し込み行の連なり）。正逆変換の双方が共有する。
  private enum ExtraRun {
    case document(Range<Int>)
    case inserted(boundary: Int, range: Range<Int>, total: Int)

    var count: Int {
      switch self {
      case .document(let lines): lines.count
      case .inserted(_, let range, _): range.count
      }
    }

    func lineRow(at index: Int, segment: Int) -> LineRow {
      switch self {
      case .document(let lines):
        LineRow(line: lines.lowerBound + index, segment: segment)
      case .inserted(let boundary, let range, let total):
        LineRow(line: boundary, offset: range.lowerBound + index - total, segment: segment)
      }
    }

    func index(of row: LineRow) -> Int? {
      switch self {
      case .document(let lines):
        guard row.offset == 0, lines.contains(row.line) else { return nil }
        return row.line - lines.lowerBound
      case .inserted(let boundary, let range, let total):
        guard row.offset < 0, row.line == boundary else { return nil }
        let position = total + row.offset
        guard range.contains(position) else { return nil }
        return position - range.lowerBound
      }
    }
  }

  private func extraRuns(beforeHead headLine: Int) -> [ExtraRun] {
    var runs: [ExtraRun] = []
    for segIndex in firstSegment(
      endingAtOrAfter: headLine, upperBound: \.head.upperBound)..<segments
      .count
    {
      let seg = segments[segIndex]
      if seg.head.lowerBound > headLine { break }
      switch seg.kind {
      case .staged, .unstaged:
        guard headLine == seg.head.upperBound else { continue }
        let first =
          side
          ? seg.worktree.lowerBound + min(seg.head.count, seg.worktree.count)
          : seg.worktree.lowerBound
        if first < seg.worktree.upperBound {
          runs.append(.document(first..<seg.worktree.upperBound))
        }
      case .overlap(let sHunks, let uHunks):
        appendUpperExtraRuns(beforeHead: headLine, segIndex: segIndex, staged: sHunks, to: &runs)
        if headLine == seg.head.upperBound {
          appendLowerExtraRuns(segIndex: segIndex, staged: sHunks, unstaged: uHunks, to: &runs)
        }
      }
    }
    return runs
  }

  private func appendUpperExtraRuns(
    beforeHead headLine: Int, segIndex: Int, staged sHunks: [LineHunk], to runs: inout [ExtraRun]
  ) {
    let seg = segments[segIndex]
    let boundary = seg.worktree.lowerBound
    var (cursor, hPos) = (0, seg.head.lowerBound)
    var span: (before: Int, total: Int)?
    for hunk in sHunks {
      cursor += hunk.oldLines.lowerBound - hPos
      let extra = side ? max(0, hunk.newLines.count - hunk.oldLines.count) : hunk.newLines.count
      if hunk.oldLines.upperBound == headLine, extra > 0 {
        let resolved = span ?? boundarySpan(at: boundary, segIndex: segIndex)
        span = resolved
        let start = resolved.before + cursor + hunk.oldLines.count
        runs.append(
          .inserted(boundary: boundary, range: start..<(start + extra), total: resolved.total))
      }
      cursor += stagedHunkRows(hunk)
      hPos = hunk.oldLines.upperBound
    }
  }

  private func appendLowerExtraRuns(
    segIndex: Int, staged sHunks: [LineHunk], unstaged uHunks: [LineHunk],
    to runs: inout [ExtraRun]
  ) {
    let seg = segments[segIndex]
    let stagedCount = stagedInsertedCount(in: seg, staged: sHunks)
    var wPos = seg.worktree.lowerBound
    var lastBoundary: Int?
    var boundaryCursor = 0
    func appendInserted(at boundary: Int, count: Int) {
      if lastBoundary != boundary {
        lastBoundary = boundary
        boundaryCursor = boundary == seg.worktree.lowerBound ? stagedCount : 0
      }
      let (before, total) = boundarySpan(at: boundary, segIndex: segIndex)
      let start = before + boundaryCursor
      boundaryCursor += count
      runs.append(.inserted(boundary: boundary, range: start..<(start + count), total: total))
    }
    for hunk in uHunks {
      if hunk.newLines.lowerBound > wPos { runs.append(.document(wPos..<hunk.newLines.lowerBound)) }
      if !side {
        if !hunk.oldLines.isEmpty {
          appendInserted(at: hunk.newLines.lowerBound, count: hunk.oldLines.count)
        }
        if !hunk.newLines.isEmpty { runs.append(.document(hunk.newLines)) }
      } else {
        if !hunk.newLines.isEmpty { runs.append(.document(hunk.newLines)) }
        let pads = hunk.oldLines.count - hunk.newLines.count
        if pads > 0 { appendInserted(at: hunk.newLines.upperBound, count: pads) }
      }
      wPos = hunk.newLines.upperBound
    }
    if seg.worktree.upperBound > wPos { runs.append(.document(wPos..<seg.worktree.upperBound)) }
  }

  private func extraAnchor(for row: LineRow, beforeHead headLine: Int) -> DiffRows.Anchor {
    let runs = extraRuns(beforeHead: headLine)
    let total = runs.reduce(0) { $0 + $1.count }
    var cursor = 0
    for run in runs {
      if let offset = run.index(of: row) {
        return DiffRows.Anchor(line: headLine, added: cursor + offset - total, segment: row.segment)
      }
      cursor += run.count
    }
    return DiffRows.Anchor(line: headLine, added: 0, segment: row.segment)
  }

  private func anchorInWorktree(line: Int, segment: Int, of seg: DiffLayers.Segment)
    -> DiffRows.Anchor
  {
    if side {
      switch seg.kind {
      case .staged, .unstaged:
        let row = line - seg.worktree.lowerBound
        if row < seg.head.count {
          return DiffRows.Anchor(line: seg.head.lowerBound + row, added: 0, segment: segment)
        }
      case .overlap: break
      }
    }
    return extraAnchor(for: LineRow(line: line, segment: segment), beforeHead: seg.head.upperBound)
  }

  private func anchorInBoundary(_ top: LineRow) -> DiffRows.Anchor? {
    let boundary = top.line
    let total = boundaryInsertedTotal(at: boundary)
    guard total > 0 else { return nil }
    let raw = total + max(top.offset, -total - 1)
    let target = max(0, raw)
    let segment = raw >= 0 ? top.segment : 0
    let clampedRow = LineRow(line: boundary, offset: target - total, segment: segment)
    var cursor = 0
    for seg in segments[firstWorktreeSegment(endingAtOrAfter: boundary)...] {
      if seg.worktree.lowerBound > boundary { break }
      let count = segmentInsertedCount(seg, at: boundary)
      guard count > 0 else { continue }
      if target < cursor + count {
        return anchorInSegmentBoundary(seg, row: clampedRow, index: target - cursor)
      }
      cursor += count
    }
    return nil
  }

  private func anchorInSegmentBoundary(
    _ seg: DiffLayers.Segment, row: LineRow, index: Int
  ) -> DiffRows.Anchor {
    switch seg.kind {
    case .staged, .unstaged:
      let base = side ? seg.head.lowerBound + seg.worktree.count : seg.head.lowerBound
      return DiffRows.Anchor(line: base + index, added: 0, segment: row.segment)
    case .overlap(let sHunks, _):
      if row.line == seg.worktree.lowerBound, index < stagedInsertedCount(in: seg, staged: sHunks) {
        return anchorInStagedOverlap(index: index, row: row, in: seg, staged: sHunks)
      }
      return extraAnchor(for: row, beforeHead: seg.head.upperBound)
    }
  }

  private func anchorInStagedOverlap(
    index: Int, row: LineRow, in seg: DiffLayers.Segment, staged sHunks: [LineHunk]
  ) -> DiffRows.Anchor {
    var (cursor, hPos) = (0, seg.head.lowerBound)
    for hunk in sHunks {
      let gap = hunk.oldLines.lowerBound - hPos
      if index < cursor + gap {
        return DiffRows.Anchor(line: hPos + (index - cursor), added: 0, segment: row.segment)
      }
      cursor += gap
      let hunkRows = stagedHunkRows(hunk)
      if index < cursor + hunkRows {
        let offset = index - cursor
        if offset < hunk.oldLines.count {
          return DiffRows.Anchor(
            line: hunk.oldLines.lowerBound + offset, added: 0, segment: row.segment)
        }
        return extraAnchor(for: row, beforeHead: hunk.oldLines.upperBound)
      }
      cursor += hunkRows
      hPos = hunk.oldLines.upperBound
    }
    return DiffRows.Anchor(line: hPos + (index - cursor), added: 0, segment: row.segment)
  }

  private func lineRowInHead(_ headLine: Int, segment: Int, segIndex: Int) -> LineRow {
    let seg = segments[segIndex]
    switch seg.kind {
    case .staged, .unstaged:
      let row = headLine - seg.head.lowerBound
      if side {
        if row < seg.worktree.count {
          return LineRow(line: seg.worktree.lowerBound + row, segment: segment)
        }
        let boundary = seg.worktree.upperBound
        let (before, total) = boundarySpan(at: boundary, segIndex: segIndex)
        return LineRow(
          line: boundary, offset: before + (row - seg.worktree.count) - total, segment: segment)
      }
      let boundary = seg.worktree.lowerBound
      let (before, total) = boundarySpan(at: boundary, segIndex: segIndex)
      return LineRow(line: boundary, offset: before + row - total, segment: segment)
    case .overlap(let sHunks, _):
      let boundary = seg.worktree.lowerBound
      let (before, total) = boundarySpan(at: boundary, segIndex: segIndex)
      let idx = stagedOffset(ofHeadLine: headLine, in: seg, staged: sHunks)
      return LineRow(line: boundary, offset: before + idx - total, segment: segment)
    }
  }

  private func stagedOffset(
    ofHeadLine headLine: Int, in seg: DiffLayers.Segment, staged sHunks: [LineHunk]
  ) -> Int {
    var (cursor, hPos) = (0, seg.head.lowerBound)
    for hunk in sHunks {
      if headLine < hunk.oldLines.lowerBound { return cursor + (headLine - hPos) }
      cursor += hunk.oldLines.lowerBound - hPos
      if headLine < hunk.oldLines.upperBound {
        return cursor + (headLine - hunk.oldLines.lowerBound)
      }
      cursor += stagedHunkRows(hunk)
      hPos = hunk.oldLines.upperBound
    }
    return cursor + (headLine - hPos)
  }
}
