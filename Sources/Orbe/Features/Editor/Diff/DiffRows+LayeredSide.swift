import Foundation
import OrbeEditorCore

/// 3 層並列差分の統一ビルダー。
extension DiffRows {
  struct LayeredSideBuilder {
    private let layers: LayeredCorrespondence
    private let stage: LayeredStage
    /// 重なりの外の、ステージ済みの行の型（操作の無い並びでは、未ステージの行と分けない）。
    private let stagedStyles: RowStyles
    private var builder: StageGutterBuilder
    private var left: SideWriter
    private var right: SideWriter

    init(
      _ layers: LayeredCorrespondence, old: Side, new: Side, stage: LayeredStage,
      stagedStyles: RowStyles
    ) {
      self.layers = layers
      self.stage = stage
      self.stagedStyles = stagedStyles
      self.builder = StageGutterBuilder(
        selection: stage.selection, hunks: layers.segments.count)
      self.left = SideWriter(limit: old.lines, hunks: layers.segments.count)
      self.right = SideWriter(limit: new.lines, hunks: layers.segments.count)
    }

    mutating func build(folds: [DiffFolds.Fold]) -> StagedSide {
      for seg in layers.segments {
        switch seg.kind {
        case .staged:
          builder.appendSideHunk(
            StageHunkMap(
              bucket: .staged, valid: stage.stagedValid,
              blocks: layers.staged.blocks(in: LineHunk(old: seg.head, new: seg.index)),
              display: (seg.head, seg.worktree)),
            styles: stagedStyles, left: &left, right: &right)
        case .unstaged:
          builder.appendSideHunk(
            StageHunkMap(
              bucket: .unstaged, valid: stage.unstagedValid,
              blocks: layers.unstaged.blocks(in: LineHunk(old: seg.index, new: seg.worktree)),
              display: (seg.head, seg.worktree)),
            styles: .forTwoWay(.unstaged), left: &left, right: &right)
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
        actions: builder.actions)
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
        builder.appendSideHunk(
          StageHunkMap(
            bucket: .staged, valid: stage.stagedValid, blocks: layers.staged.blocks(in: hunk)),
          styles: .overlapStaged, rightAs: .inserted(boundary: rightBoundary), left: &left,
          right: &right)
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
        builder.appendSideHunk(
          StageHunkMap(
            bucket: .unstaged, valid: stage.unstagedValid, blocks: layers.unstaged.blocks(in: hunk)),
          styles: .overlapUnstaged, leftAs: .inserted(boundary: leftBoundary), left: &left,
          right: &right)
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
  }
}
