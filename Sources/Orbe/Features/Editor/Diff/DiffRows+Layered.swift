import Foundation
import OrbeEditorCore

/// 3 層差分（HEAD・index・作業ツリー）の並びの純関数。
/// 同一境に `.lines` と `.rowBand` が複数並ぶ順を厳密に保つため、境の昇順ビルダーで直接構築する。
extension DiffRows {
  /// 3 層インライン——出どころは呼び手が `[old]`（重なりありなら `[old, middle]`）を添える。
  /// 上段の `HEAD` 行は `source: 0, showsNumber: true`、`index` 行は `source: 1, showsNumber: false`。
  static func layeredInline(
    _ segments: [DiffLayers.Segment], new: Side, folds: [DiffFolds.Fold] = []
  ) -> SurfaceRows {
    var insertions = InsertionBuilder()
    var spans = Spans(limit: new.lines)
    var oldNext = 0
    var newNext = 0
    for seg in segments {
      if seg.worktree.lowerBound > newNext {
        spans.add(newNext, otherNumber: oldNext + 1)
      }
      switch seg.kind {
      case .staged, .unstaged:
        if !seg.head.isEmpty {
          insertions.appendLines(
            at: seg.worktree.lowerBound,
            seg.head.map {
              InsertedLine(line: $0, source: 0, showsNumber: true, style: DiffStyle.removed)
            }
          )
        }
        if !seg.worktree.isEmpty {
          spans.add(seg.worktree.lowerBound, style: DiffStyle.added)
        }
      case .overlap(let sHunks, let uHunks):
        appendInlineOverlap(
          seg, staged: sHunks, unstaged: uHunks, insertions: &insertions, spans: &spans)
      }
      oldNext = seg.head.upperBound
      newNext = seg.worktree.upperBound
    }
    if newNext < new.lines {
      spans.add(newNext, otherNumber: oldNext + 1)
    }
    return SurfaceRows(
      insertions: insertions.finish(), spans: spans.items, folds: folds.map(\.new))
  }

  private static func appendInlineOverlap(
    _ seg: DiffLayers.Segment, staged sHunks: [LineHunk], unstaged uHunks: [LineHunk],
    insertions: inout InsertionBuilder, spans: inout Spans
  ) {
    let headBoundary = seg.worktree.lowerBound
    insertions.appendBand(at: headBoundary, DiffStepBand.stagedCap)
    var hPos = seg.head.lowerBound
    for hunk in sHunks {
      if hunk.oldLines.lowerBound > hPos {
        insertions.appendLines(
          at: headBoundary,
          (hPos..<hunk.oldLines.lowerBound).map {
            InsertedLine(line: $0, source: 0, showsNumber: true, style: DiffStyle.stepStagedContext)
          })
      }
      if !hunk.oldLines.isEmpty {
        insertions.appendLines(
          at: headBoundary,
          hunk.oldLines.map {
            InsertedLine(line: $0, source: 0, showsNumber: true, style: DiffStyle.stepStagedRemoved)
          })
      }
      if !hunk.newLines.isEmpty {
        insertions.appendLines(
          at: headBoundary,
          hunk.newLines.map {
            InsertedLine(line: $0, source: 1, showsNumber: false, style: DiffStyle.stepStagedAdded)
          })
      }
      hPos = hunk.oldLines.upperBound
    }
    if seg.head.upperBound > hPos {
      insertions.appendLines(
        at: headBoundary,
        (hPos..<seg.head.upperBound).map {
          InsertedLine(line: $0, source: 0, showsNumber: true, style: DiffStyle.stepStagedContext)
        })
    }
    insertions.appendBand(at: headBoundary, DiffStepBand.unstagedCap)
    var wPos = seg.worktree.lowerBound
    for hunk in uHunks {
      if hunk.newLines.lowerBound > wPos {
        spans.add(wPos, style: DiffStyle.stepUnstagedContext)
      }
      if !hunk.oldLines.isEmpty {
        insertions.appendLines(
          at: hunk.newLines.lowerBound,
          hunk.oldLines.map {
            InsertedLine(
              line: $0, source: 1, showsNumber: false, style: DiffStyle.stepUnstagedRemoved)
          })
      }
      if !hunk.newLines.isEmpty {
        spans.add(hunk.newLines.lowerBound, style: DiffStyle.stepUnstagedAdded)
      }
      wPos = hunk.newLines.upperBound
    }
    if seg.worktree.upperBound > wPos {
      spans.add(wPos, style: DiffStyle.stepUnstagedContext)
    }
    insertions.appendBand(at: seg.worktree.upperBound, DiffStepBand.blockEnd)
  }

  /// 3 層並列——左面は `HEAD` 文書（重なりありなら出どころ `[middle]`）、右面は `作業ツリー` 文書（同 `[middle]`）。
  /// 左右の実在行＋差し込み行の項目数と帯の位置は全ケースで 1 対 1 一致する。
  static func layeredSide(
    _ segments: [DiffLayers.Segment], old: Side, new: Side, folds: [DiffFolds.Fold] = []
  ) -> (left: SurfaceRows, right: SurfaceRows) {
    var left = SideBuilder(limit: old.lines)
    var right = SideBuilder(limit: new.lines)
    for seg in segments {
      switch seg.kind {
      case .staged, .unstaged:
        if !seg.head.isEmpty { left.spans.add(seg.head.lowerBound, style: DiffStyle.removed) }
        if !seg.worktree.isEmpty {
          right.spans.add(seg.worktree.lowerBound, style: DiffStyle.added)
        }
        let difference = seg.worktree.count - seg.head.count
        if difference > 0 {
          left.insertions.appendPads(
            at: seg.head.upperBound, count: difference, style: DiffStyle.pad)
        } else if difference < 0 {
          right.insertions.appendPads(
            at: seg.worktree.upperBound, count: -difference, style: DiffStyle.pad)
        }
      case .overlap(let sHunks, let uHunks):
        appendSideOverlap(seg, staged: sHunks, unstaged: uHunks, left: &left, right: &right)
      }
      left.spans.add(seg.head.upperBound)
      right.spans.add(seg.worktree.upperBound)
    }
    return (
      SurfaceRows(
        insertions: left.insertions.finish(), spans: left.spans.items, folds: folds.map(\.old)),
      SurfaceRows(
        insertions: right.insertions.finish(), spans: right.spans.items, folds: folds.map(\.new))
    )
  }

  private static func appendSideOverlap(
    _ seg: DiffLayers.Segment, staged sHunks: [LineHunk], unstaged uHunks: [LineHunk],
    left: inout SideBuilder, right: inout SideBuilder
  ) {
    left.insertions.appendBand(at: seg.head.lowerBound, DiffStepBand.stagedCap)
    right.insertions.appendBand(at: seg.worktree.lowerBound, DiffStepBand.stagedCap)
    appendSideStagedStep(seg, hunks: sHunks, left: &left, right: &right)
    left.insertions.appendBand(at: seg.head.upperBound, DiffStepBand.unstagedCap)
    right.insertions.appendBand(at: seg.worktree.lowerBound, DiffStepBand.unstagedCap)
    appendSideUnstagedStep(seg, hunks: uHunks, left: &left, right: &right)
    left.insertions.appendBand(at: seg.head.upperBound, DiffStepBand.blockEnd)
    right.insertions.appendBand(at: seg.worktree.upperBound, DiffStepBand.blockEnd)
  }

  private static func appendSideStagedStep(
    _ seg: DiffLayers.Segment, hunks: [LineHunk],
    left: inout SideBuilder, right: inout SideBuilder
  ) {
    let rightBoundary = seg.worktree.lowerBound
    var hPos = seg.head.lowerBound
    var iPos = seg.index.lowerBound
    for hunk in hunks {
      if hunk.oldLines.lowerBound > hPos {
        left.spans.add(hPos, style: DiffStyle.stepStagedContext)
        right.insertions.appendLines(
          at: rightBoundary,
          (iPos..<hunk.newLines.lowerBound).map {
            InsertedLine(line: $0, source: 0, style: DiffStyle.stepStagedContext)
          })
      }
      if !hunk.oldLines.isEmpty {
        left.spans.add(hunk.oldLines.lowerBound, style: DiffStyle.stepStagedRemoved)
      }
      if !hunk.newLines.isEmpty {
        right.insertions.appendLines(
          at: rightBoundary,
          hunk.newLines.map { InsertedLine(line: $0, source: 0, style: DiffStyle.stepStagedAdded) })
      }
      let diff = hunk.newLines.count - hunk.oldLines.count
      if diff > 0 {
        left.insertions.appendPads(
          at: hunk.oldLines.upperBound, count: diff, style: DiffStyle.stepStagedPad)
      } else if diff < 0 {
        right.insertions.appendPads(
          at: rightBoundary, count: -diff, style: DiffStyle.stepStagedPad)
      }
      hPos = hunk.oldLines.upperBound
      iPos = hunk.newLines.upperBound
    }
    if seg.head.upperBound > hPos {
      left.spans.add(hPos, style: DiffStyle.stepStagedContext)
      right.insertions.appendLines(
        at: rightBoundary,
        (iPos..<seg.index.upperBound).map {
          InsertedLine(line: $0, source: 0, style: DiffStyle.stepStagedContext)
        })
    }
  }

  private static func appendSideUnstagedStep(
    _ seg: DiffLayers.Segment, hunks: [LineHunk],
    left: inout SideBuilder, right: inout SideBuilder
  ) {
    let leftBoundary = seg.head.upperBound
    var iPos = seg.index.lowerBound
    var wPos = seg.worktree.lowerBound
    for hunk in hunks {
      if hunk.newLines.lowerBound > wPos {
        left.insertions.appendLines(
          at: leftBoundary,
          (iPos..<hunk.oldLines.lowerBound).map {
            InsertedLine(line: $0, source: 0, style: DiffStyle.stepUnstagedContext)
          })
        right.spans.add(wPos, style: DiffStyle.stepUnstagedContext)
      }
      if !hunk.oldLines.isEmpty {
        left.insertions.appendLines(
          at: leftBoundary,
          hunk.oldLines.map {
            InsertedLine(line: $0, source: 0, style: DiffStyle.stepUnstagedRemoved)
          })
      }
      if !hunk.newLines.isEmpty {
        right.spans.add(hunk.newLines.lowerBound, style: DiffStyle.stepUnstagedAdded)
      }
      let diff = hunk.newLines.count - hunk.oldLines.count
      if diff > 0 {
        left.insertions.appendPads(
          at: leftBoundary, count: diff, style: DiffStyle.stepUnstagedPad)
      } else if diff < 0 {
        right.insertions.appendPads(
          at: hunk.newLines.upperBound, count: -diff, style: DiffStyle.stepUnstagedPad)
      }
      iPos = hunk.oldLines.upperBound
      wPos = hunk.newLines.upperBound
    }
    if seg.worktree.upperBound > wPos {
      left.insertions.appendLines(
        at: leftBoundary,
        (iPos..<seg.index.upperBound).map {
          InsertedLine(line: $0, source: 0, style: DiffStyle.stepUnstagedContext)
        })
      right.spans.add(wPos, style: DiffStyle.stepUnstagedContext)
    }
  }

  /// 境昇順に差し込みを積むビルダー。同じ境に連続する `.lines` だけ 1 ブロックへまとめる。
  private struct InsertionBuilder {
    private var items: [RowInsertion] = []
    private var pendingBoundary: Int?
    private var pendingLines: [InsertedLine] = []

    mutating func appendLines(at boundary: Int, _ lines: [InsertedLine]) {
      guard !lines.isEmpty else { return }
      if pendingBoundary != boundary { flush() }
      pendingBoundary = boundary
      pendingLines.append(contentsOf: lines)
    }

    mutating func appendPads(at boundary: Int, count: Int, style: Int) {
      guard count > 0 else { return }
      if pendingBoundary != boundary { flush() }
      pendingBoundary = boundary
      pendingLines.append(contentsOf: repeatElement(InsertedLine(style: style), count: count))
    }

    mutating func appendBand(at boundary: Int, _ band: Int) {
      flush()
      items.append(RowInsertion(line: boundary, content: .rowBand(band)))
    }

    mutating func finish() -> [RowInsertion] {
      flush()
      return items
    }

    private mutating func flush() {
      guard let boundary = pendingBoundary else { return }
      items.append(RowInsertion(line: boundary, content: .lines(pendingLines)))
      pendingBoundary = nil
      pendingLines = []
    }
  }

  private struct SideBuilder {
    var insertions = InsertionBuilder()
    var spans: Spans

    init(limit: Int) {
      spans = Spans(limit: limit)
    }
  }
}
