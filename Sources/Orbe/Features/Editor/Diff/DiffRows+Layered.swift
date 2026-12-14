import Foundation
import OrbeEditorCore

/// 3 層差分（HEAD・index・作業ツリー）の並びの純関数。
/// 同一境に `.lines` と `.rowBand` が複数並ぶ順を厳密に保つため、ステージ有無を 1 本のビルダーで構築する。
extension DiffRows {
  /// 3 層インライン（操作ガターなし）——出どころは呼び手が `[old]`（重なりありなら `[old, middle]`）を添える。
  /// 上段の `HEAD` 行は `source: 0, showsNumber: true`、`index` 行は `source: 1, showsNumber: false`。
  static func layeredInline(
    _ segments: [DiffLayers.Segment], new: Side, folds: [DiffFolds.Fold] = []
  ) -> SurfaceRows {
    buildLayeredInline(segments, new: new, folds: folds, stage: nil).rows
  }

  /// 3 層インライン（Changes 用——操作ガターと行番号選択属性を付与する）。
  static func stagedLayeredInline(
    _ segments: [DiffLayers.Segment], new: Side, folds: [DiffFolds.Fold] = [],
    stage: DiffStage.Context
  ) -> StagedInline {
    guard case .layered(let stagedValid, let unstagedValid) = stage.mode else {
      return StagedInline(rows: layeredInline(segments, new: new, folds: folds), actions: [])
    }
    return buildLayeredInline(
      segments, new: new, folds: folds,
      stage: LayeredStage(
        stagedValid: stagedValid, unstagedValid: unstagedValid, selection: stage.selection))
  }

  /// 3 層並列（操作ガターなし）——左面は `HEAD` 文書（重なりありなら出どころ `[middle]`）、右面は `作業ツリー` 文書（同 `[middle]`）。
  /// 左右の実在行＋差し込み行の項目数と帯の位置は全ケースで 1 対 1 一致する。
  static func layeredSide(
    _ segments: [DiffLayers.Segment], old: Side, new: Side, folds: [DiffFolds.Fold] = []
  ) -> (left: SurfaceRows, right: SurfaceRows) {
    let built = buildLayeredSide(segments, old: old, new: new, folds: folds, stage: nil)
    return (built.left, built.right)
  }

  /// 3 層並列（Changes 用——操作ガター情報を左面へ転写し、左右へ選択属性を付与する）。
  static func stagedLayeredSide(
    _ segments: [DiffLayers.Segment], old: Side, new: Side, folds: [DiffFolds.Fold] = [],
    stage: DiffStage.Context
  ) -> StagedSide {
    guard case .layered(let stagedValid, let unstagedValid) = stage.mode else {
      let plain = layeredSide(segments, old: old, new: new, folds: folds)
      return StagedSide(left: plain.left, right: plain.right, actions: [])
    }
    return buildLayeredSide(
      segments, old: old, new: new, folds: folds,
      stage: LayeredStage(
        stagedValid: stagedValid, unstagedValid: unstagedValid, selection: stage.selection))
  }

  struct LayeredStage {
    let stagedValid: DiffStage.ValidLines
    let unstagedValid: DiffStage.ValidLines
    let selection: DiffLineSelection?
  }

  private static func buildLayeredInline(
    _ segments: [DiffLayers.Segment], new: Side, folds: [DiffFolds.Fold], stage: LayeredStage?
  ) -> StagedInline {
    var emitter = LayeredInlineBuilder(limit: new.lines, stage: stage)
    return emitter.build(segments, folds: folds)
  }

  // MARK: - 3 層インライン統一ビルダー

  private struct LayeredInlineBuilder {
    let stage: LayeredStage?
    var builder: StageGutterBuilder?
    var insertions = InsertionWriter()
    var spans: SpanWriter

    init(limit: Int, stage: LayeredStage?) {
      self.stage = stage
      self.builder = stage.map { StageGutterBuilder(selection: $0.selection) }
      self.spans = SpanWriter(limit: limit)
    }

    mutating func build(_ segments: [DiffLayers.Segment], folds: [DiffFolds.Fold]) -> StagedInline {
      var oldNext = 0
      var newNext = 0
      for seg in segments {
        if seg.worktree.lowerBound > newNext {
          spans.emit(newNext, otherNumber: oldNext + 1)
        }
        switch seg.kind {
        case .staged:
          appendNonOverlap(seg, bucket: .staged, model: (seg.head, seg.index))
        case .unstaged:
          appendNonOverlap(seg, bucket: .unstaged, model: (seg.index, seg.worktree))
        case .overlap(let sHunks, let uHunks):
          appendOverlap(seg, staged: sHunks, unstaged: uHunks)
        }
        oldNext = seg.head.upperBound
        newNext = seg.worktree.upperBound
      }
      if newNext < spans.limit { spans.emit(newNext, otherNumber: oldNext + 1) }
      return StagedInline(
        rows: SurfaceRows(
          insertions: insertions.finish(), spans: spans.items, folds: folds.map(\.new)),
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
        gutter.appendInlineHunk(
          map, styles: .forTwoWay(bucket), source: 0, insertions: &insertions, spans: &spans)
        builder = gutter
        return
      }
      if !seg.head.isEmpty {
        insertions.appendLines(
          at: seg.worktree.lowerBound,
          seg.head.map {
            InsertedLine(line: $0, source: 0, showsNumber: true, style: DiffStyle.removed)
          })
      }
      if !seg.worktree.isEmpty {
        spans.emit(seg.worktree.lowerBound, style: DiffStyle.added)
      }
    }

    private mutating func appendOverlap(
      _ seg: DiffLayers.Segment, staged sHunks: [LineHunk], unstaged uHunks: [LineHunk]
    ) {
      let headBoundary = seg.worktree.lowerBound
      insertions.appendBand(at: headBoundary, DiffStepBand.stagedCap)
      appendStagedStep(seg, hunks: sHunks)
      insertions.appendBand(at: headBoundary, DiffStepBand.unstagedCap)
      appendUnstagedStep(seg, hunks: uHunks)
      insertions.appendBand(at: seg.worktree.upperBound, DiffStepBand.blockEnd)
    }

    private mutating func appendStagedStep(_ seg: DiffLayers.Segment, hunks: [LineHunk]) {
      let boundary = seg.worktree.lowerBound
      var hPos = seg.head.lowerBound
      for hunk in hunks {
        if hunk.oldLines.lowerBound > hPos {
          insertions.appendLines(
            at: boundary,
            (hPos..<hunk.oldLines.lowerBound).map {
              InsertedLine(
                line: $0, source: 0, showsNumber: true, style: DiffStyle.stepStagedContext)
            })
        }
        appendStagedHunk(hunk, boundary: boundary)
        hPos = hunk.oldLines.upperBound
      }
      if seg.head.upperBound > hPos {
        insertions.appendLines(
          at: boundary,
          (hPos..<seg.head.upperBound).map {
            InsertedLine(line: $0, source: 0, showsNumber: true, style: DiffStyle.stepStagedContext)
          })
      }
    }

    private mutating func appendStagedHunk(_ hunk: LineHunk, boundary: Int) {
      if let stage, var gutter = builder {
        let map = StageHunkMap(
          bucket: .staged, valid: stage.stagedValid, oldDisplay: hunk.oldLines,
          newDisplay: hunk.newLines)
        var state = gutter.beginHunk(map)
        for line in hunk.oldLines {
          let row = gutter.inlineRowState(side: .old, modelLine: line, map: map, state: &state)
          insertions.appendLine(
            at: boundary,
            InsertedLine(
              line: line, source: 0, showsNumber: true, style: DiffStyle.stepStagedRemoved,
              override: row.override, gutterFill: row.gutter.fill,
              gutterButtons: row.gutter.buttons, numberSelectGroup: row.gutter.selectGroup))
        }
        for line in hunk.newLines {
          let row = gutter.inlineRowState(side: .new, modelLine: line, map: map, state: &state)
          insertions.appendLine(
            at: boundary,
            InsertedLine(
              line: line, source: 1, showsNumber: false, style: DiffStyle.stepStagedAdded,
              override: row.override, gutterFill: row.gutter.fill,
              gutterButtons: row.gutter.buttons, numberSelectGroup: row.gutter.selectGroup))
        }
        builder = gutter
        return
      }
      if !hunk.oldLines.isEmpty {
        insertions.appendLines(
          at: boundary,
          hunk.oldLines.map {
            InsertedLine(line: $0, source: 0, showsNumber: true, style: DiffStyle.stepStagedRemoved)
          })
      }
      if !hunk.newLines.isEmpty {
        insertions.appendLines(
          at: boundary,
          hunk.newLines.map {
            InsertedLine(line: $0, source: 1, showsNumber: false, style: DiffStyle.stepStagedAdded)
          })
      }
    }

    private mutating func appendUnstagedStep(_ seg: DiffLayers.Segment, hunks: [LineHunk]) {
      var wPos = seg.worktree.lowerBound
      for hunk in hunks {
        if hunk.newLines.lowerBound > wPos {
          spans.emit(wPos, style: DiffStyle.stepUnstagedContext)
        }
        if let stage, var gutter = builder {
          let map = StageHunkMap(
            bucket: .unstaged, valid: stage.unstagedValid, oldDisplay: hunk.oldLines,
            newDisplay: hunk.newLines)
          gutter.appendInlineHunk(
            map, styles: .overlapUnstaged, source: 1, insertions: &insertions, spans: &spans)
          builder = gutter
        } else {
          if !hunk.oldLines.isEmpty {
            insertions.appendLines(
              at: hunk.newLines.lowerBound,
              hunk.oldLines.map {
                InsertedLine(
                  line: $0, source: 1, showsNumber: false, style: DiffStyle.stepUnstagedRemoved)
              })
          }
          if !hunk.newLines.isEmpty {
            spans.emit(hunk.newLines.lowerBound, style: DiffStyle.stepUnstagedAdded)
          }
        }
        wPos = hunk.newLines.upperBound
      }
      if seg.worktree.upperBound > wPos {
        spans.emit(wPos, style: DiffStyle.stepUnstagedContext)
      }
    }
  }
}
