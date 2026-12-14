import Foundation
import OrbeEditorCore

/// 3 層並列差分の統一ビルダー（ステージ有無を `LayeredStage?` で 1 本化する）。
extension DiffRows {
  static func buildLayeredSide(
    _ segments: [DiffLayers.Segment], old: Side, new: Side, folds: [DiffFolds.Fold],
    stage: LayeredStage?
  ) -> StagedSide {
    var emitter = LayeredSideBuilder(oldLimit: old.lines, newLimit: new.lines, stage: stage)
    return emitter.build(segments, folds: folds)
  }

  private struct LayeredSideBuilder {
    let stage: LayeredStage?
    var builder: StageGutterBuilder?
    var left: SideWriter
    var right: SideWriter

    init(oldLimit: Int, newLimit: Int, stage: LayeredStage?) {
      self.stage = stage
      self.builder = stage.map { StageGutterBuilder(selection: $0.selection) }
      self.left = SideWriter(limit: oldLimit)
      self.right = SideWriter(limit: newLimit)
    }

    mutating func build(_ segments: [DiffLayers.Segment], folds: [DiffFolds.Fold]) -> StagedSide {
      for seg in segments {
        switch seg.kind {
        case .staged:
          appendNonOverlap(seg, bucket: .staged, model: (seg.head, seg.index))
        case .unstaged:
          appendNonOverlap(seg, bucket: .unstaged, model: (seg.index, seg.worktree))
        case .overlap(let sHunks, let uHunks):
          appendOverlap(seg, staged: sHunks, unstaged: uHunks)
        }
        left.spans.emit(seg.head.upperBound)
        right.spans.emit(seg.worktree.upperBound)
      }
      return StagedSide(
        left: SurfaceRows(
          insertions: left.insertions.finish(), spans: left.spans.items, folds: folds.map(\.old)),
        right: SurfaceRows(
          insertions: right.insertions.finish(), spans: right.spans.items, folds: folds.map(\.new)),
        actions: builder?.actions ?? [])
    }

    private mutating func appendNonOverlap(
      _ seg: DiffLayers.Segment, bucket: DiffStageBucket, model: (old: Range<Int>, new: Range<Int>)
    ) {
      if let stage, var gutter = builder {
        let valid = bucket == .staged ? stage.stagedValid : stage.unstagedValid
        let map = StageHunkMap(
          bucket: bucket, valid: valid, oldDisplay: seg.head, newDisplay: seg.worktree,
          model: model)
        gutter.appendSideDocumentHunk(map, styles: .forTwoWay(bucket), left: &left, right: &right)
        builder = gutter
        return
      }
      if !seg.head.isEmpty { left.spans.emit(seg.head.lowerBound, style: DiffStyle.removed) }
      if !seg.worktree.isEmpty { right.spans.emit(seg.worktree.lowerBound, style: DiffStyle.added) }
      let difference = seg.worktree.count - seg.head.count
      if difference > 0 {
        left.insertions.appendPads(
          at: seg.head.upperBound, count: difference, style: DiffStyle.pad)
      } else if difference < 0 {
        right.insertions.appendPads(
          at: seg.worktree.upperBound, count: -difference, style: DiffStyle.pad)
      }
    }

    private mutating func appendOverlap(
      _ seg: DiffLayers.Segment, staged sHunks: [LineHunk], unstaged uHunks: [LineHunk]
    ) {
      left.insertions.appendBand(at: seg.head.lowerBound, DiffStepBand.stagedCap)
      right.insertions.appendBand(at: seg.worktree.lowerBound, DiffStepBand.stagedCap)
      appendStagedStep(seg, hunks: sHunks)
      left.insertions.appendBand(at: seg.head.upperBound, DiffStepBand.unstagedCap)
      right.insertions.appendBand(at: seg.worktree.lowerBound, DiffStepBand.unstagedCap)
      appendUnstagedStep(seg, hunks: uHunks)
      left.insertions.appendBand(at: seg.head.upperBound, DiffStepBand.blockEnd)
      right.insertions.appendBand(at: seg.worktree.upperBound, DiffStepBand.blockEnd)
    }

    private mutating func appendStagedStep(_ seg: DiffLayers.Segment, hunks: [LineHunk]) {
      let rightBoundary = seg.worktree.lowerBound
      var hPos = seg.head.lowerBound
      var iPos = seg.index.lowerBound
      for hunk in hunks {
        if hunk.oldLines.lowerBound > hPos {
          left.spans.emit(hPos, style: DiffStyle.stepStagedContext)
          right.insertions.appendLines(
            at: rightBoundary,
            (iPos..<hunk.newLines.lowerBound).map {
              InsertedLine(line: $0, source: 0, style: DiffStyle.stepStagedContext)
            })
        }
        appendStagedHunk(hunk, rightBoundary: rightBoundary)
        hPos = hunk.oldLines.upperBound
        iPos = hunk.newLines.upperBound
      }
      if seg.head.upperBound > hPos {
        left.spans.emit(hPos, style: DiffStyle.stepStagedContext)
        right.insertions.appendLines(
          at: rightBoundary,
          (iPos..<seg.index.upperBound).map {
            InsertedLine(line: $0, source: 0, style: DiffStyle.stepStagedContext)
          })
      }
    }

    private mutating func appendStagedHunk(_ hunk: LineHunk, rightBoundary: Int) {
      guard let stage, var gutter = builder else {
        appendPlainStagedHunk(hunk, rightBoundary: rightBoundary)
        return
      }
      let map = StageHunkMap(
        bucket: .staged, valid: stage.stagedValid, oldDisplay: hunk.oldLines,
        newDisplay: hunk.newLines)
      var state = gutter.beginHunk(map)
      if !state.intersects {
        appendNonIntersectingSideStagedHunk(
          map, rightBoundary: rightBoundary, state: &state, gutter: &gutter)
        builder = gutter
        return
      }
      let count = max(hunk.oldLines.count, hunk.newLines.count)
      for k in 0..<count {
        let row = gutter.sideRowState(k: k, map: map, state: &state)
        if k < hunk.oldLines.count {
          left.spans.emit(
            hunk.oldLines.lowerBound + k, style: DiffStyle.stepStagedRemoved,
            override: row.leftOverride,
            gutter: GutterAttrs(
              fill: row.gutterFill, buttons: row.gutterButtons, selectGroup: row.leftSelectGroup))
        } else {
          left.insertions.appendLine(
            at: hunk.oldLines.upperBound,
            InsertedLine(
              style: DiffStyle.stepStagedPad, gutterFill: row.gutterFill,
              gutterButtons: row.gutterButtons))
        }
        if k < hunk.newLines.count {
          right.insertions.appendLine(
            at: rightBoundary,
            InsertedLine(
              line: hunk.newLines.lowerBound + k, source: 0, style: DiffStyle.stepStagedAdded,
              override: row.rightOverride, numberSelectGroup: row.rightSelectGroup))
        } else {
          right.insertions.appendLine(
            at: rightBoundary, InsertedLine(style: DiffStyle.stepStagedPad))
        }
      }
      builder = gutter
    }

    private mutating func appendNonIntersectingSideStagedHunk(
      _ map: StageHunkMap, rightBoundary: Int, state: inout StageHunkState,
      gutter: inout StageGutterBuilder
    ) {
      gutter.emitNonIntersectingSideLeftDocument(
        map, style: DiffStyle.stepStagedRemoved, state: &state, spans: &left.spans)
      gutter.emitNonIntersectingSideLeftPads(
        map, style: DiffStyle.stepStagedPad, boundary: map.oldDisplay.upperBound, state: &state,
        insertions: &left.insertions)
      let newValid = state.validNew.count
      for k in 0..<map.newDisplay.count {
        right.insertions.appendLine(
          at: rightBoundary,
          InsertedLine(
            line: map.newDisplay.lowerBound + k, source: 0, style: DiffStyle.stepStagedAdded,
            numberSelectGroup: k < newValid ? DiffStageBucket.staged.rawValue : nil))
      }
      right.insertions.appendPads(
        at: rightBoundary, count: map.oldDisplay.count - map.newDisplay.count,
        style: DiffStyle.stepStagedPad)
    }

    private mutating func appendPlainStagedHunk(_ hunk: LineHunk, rightBoundary: Int) {
      if !hunk.oldLines.isEmpty {
        left.spans.emit(hunk.oldLines.lowerBound, style: DiffStyle.stepStagedRemoved)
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
    }

    private mutating func appendUnstagedStep(_ seg: DiffLayers.Segment, hunks: [LineHunk]) {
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
          right.spans.emit(wPos, style: DiffStyle.stepUnstagedContext)
        }
        appendUnstagedHunk(hunk, leftBoundary: leftBoundary)
        iPos = hunk.oldLines.upperBound
        wPos = hunk.newLines.upperBound
      }
      if seg.worktree.upperBound > wPos {
        left.insertions.appendLines(
          at: leftBoundary,
          (iPos..<seg.index.upperBound).map {
            InsertedLine(line: $0, source: 0, style: DiffStyle.stepUnstagedContext)
          })
        right.spans.emit(wPos, style: DiffStyle.stepUnstagedContext)
      }
    }

    private mutating func appendUnstagedHunk(_ hunk: LineHunk, leftBoundary: Int) {
      guard let stage, var gutter = builder else {
        appendPlainUnstagedHunk(hunk, leftBoundary: leftBoundary)
        return
      }
      let map = StageHunkMap(
        bucket: .unstaged, valid: stage.unstagedValid, oldDisplay: hunk.oldLines,
        newDisplay: hunk.newLines)
      var state = gutter.beginHunk(map)
      if !state.intersects {
        appendNonIntersectingSideUnstagedHunk(
          map, leftBoundary: leftBoundary, state: &state, gutter: &gutter)
        builder = gutter
        return
      }
      let count = max(hunk.oldLines.count, hunk.newLines.count)
      for k in 0..<count {
        let row = gutter.sideRowState(k: k, map: map, state: &state)
        if k < hunk.oldLines.count {
          left.insertions.appendLine(
            at: leftBoundary,
            InsertedLine(
              line: hunk.oldLines.lowerBound + k, source: 0, style: DiffStyle.stepUnstagedRemoved,
              override: row.leftOverride, gutterFill: row.gutterFill,
              gutterButtons: row.gutterButtons, numberSelectGroup: row.leftSelectGroup))
        } else {
          left.insertions.appendLine(
            at: leftBoundary,
            InsertedLine(
              style: DiffStyle.stepUnstagedPad, gutterFill: row.gutterFill,
              gutterButtons: row.gutterButtons))
        }
        if k < hunk.newLines.count {
          right.spans.emit(
            hunk.newLines.lowerBound + k, style: DiffStyle.stepUnstagedAdded,
            override: row.rightOverride,
            gutter: GutterAttrs(selectGroup: row.rightSelectGroup))
        } else {
          right.insertions.appendLine(
            at: hunk.newLines.upperBound, InsertedLine(style: DiffStyle.stepUnstagedPad))
        }
      }
      builder = gutter
    }

    private mutating func appendNonIntersectingSideUnstagedHunk(
      _ map: StageHunkMap, leftBoundary: Int, state: inout StageHunkState,
      gutter: inout StageGutterBuilder
    ) {
      for k in 0..<map.oldDisplay.count {
        let row = gutter.sideRowState(k: k, map: map, state: &state)
        left.insertions.appendLine(
          at: leftBoundary,
          InsertedLine(
            line: map.oldDisplay.lowerBound + k, source: 0, style: DiffStyle.stepUnstagedRemoved,
            gutterFill: row.gutterFill, gutterButtons: row.gutterButtons,
            numberSelectGroup: row.leftSelectGroup))
      }
      gutter.emitNonIntersectingSideLeftPads(
        map, style: DiffStyle.stepUnstagedPad, boundary: leftBoundary, state: &state,
        insertions: &left.insertions)
      gutter.emitNonIntersectingSideRightDocument(
        map, style: DiffStyle.stepUnstagedAdded, state: state, spans: &right.spans)
      right.insertions.appendPads(
        at: map.newDisplay.upperBound, count: map.oldDisplay.count - map.newDisplay.count,
        style: DiffStyle.stepUnstagedPad)
    }

    private mutating func appendPlainUnstagedHunk(_ hunk: LineHunk, leftBoundary: Int) {
      if !hunk.oldLines.isEmpty {
        left.insertions.appendLines(
          at: leftBoundary,
          hunk.oldLines.map {
            InsertedLine(line: $0, source: 0, style: DiffStyle.stepUnstagedRemoved)
          })
      }
      if !hunk.newLines.isEmpty {
        right.spans.emit(hunk.newLines.lowerBound, style: DiffStyle.stepUnstagedAdded)
      }
      let diff = hunk.newLines.count - hunk.oldLines.count
      if diff > 0 {
        left.insertions.appendPads(
          at: leftBoundary, count: diff, style: DiffStyle.stepUnstagedPad)
      } else if diff < 0 {
        right.insertions.appendPads(
          at: hunk.newLines.upperBound, count: -diff, style: DiffStyle.stepUnstagedPad)
      }
    }
  }
}
