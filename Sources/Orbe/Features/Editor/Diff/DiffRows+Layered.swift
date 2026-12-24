import Foundation
import OrbeEditorCore

/// 3 層差分（HEAD・index・作業ツリー）の並びの純関数。
/// 同一境に `.lines` と `.rowBand` が複数並ぶ順を厳密に保つため、ステージ有無を 1 本のビルダーで構築する。
extension DiffRows {
  /// 3 層インライン（操作ガターなし）——出どころは呼び手が `[old]`（重なりありなら `[old, middle]`）を添える。
  /// 上段の `HEAD` 行（対の行を含む）は `source: 0, showsNumber: true`、`index` 行は `source: 1, showsNumber: false`。ほかの対の行は
  /// 作業ツリーの文書行。
  static func layeredInline(
    _ layers: LayeredCorrespondence, new: Side, folds: [DiffFolds.Fold] = []
  ) -> SurfaceRows {
    var builder = LayeredInlineBuilder(
      layers, limit: new.lines, stage: .unavailable, stagedStyles: .forTwoWay(.unstaged))
    return builder.build(folds: folds).rows
  }

  /// 3 層インライン（Changes 用——操作ガターと行番号選択属性を付与する）。
  static func stagedLayeredInline(
    _ layers: LayeredCorrespondence, new: Side, folds: [DiffFolds.Fold] = [],
    stage: DiffStage.Context
  ) -> StagedInline {
    guard case .layered(let stagedValid, let unstagedValid) = stage.mode else {
      return StagedInline(rows: layeredInline(layers, new: new, folds: folds), actions: [])
    }
    var builder = LayeredInlineBuilder(
      layers, limit: new.lines,
      stage: LayeredStage(
        stagedValid: stagedValid, unstagedValid: unstagedValid, selection: stage.selection),
      stagedStyles: .forTwoWay(.staged))
    return builder.build(folds: folds)
  }

  /// 3 層並列（操作ガターなし）——左面は `HEAD` 文書（重なりありなら出どころ `[middle]`）、右面は `作業ツリー` 文書（同 `[middle]`）。
  /// 左右の実在行＋差し込み行の項目数と帯の位置は全ケースで 1 対 1 一致する。
  static func layeredSide(
    _ layers: LayeredCorrespondence, old: Side, new: Side, folds: [DiffFolds.Fold] = []
  ) -> (left: SurfaceRows, right: SurfaceRows) {
    var builder = LayeredSideBuilder(
      layers, old: old, new: new, stage: .unavailable, stagedStyles: .forTwoWay(.unstaged))
    let built = builder.build(folds: folds)
    return (built.left, built.right)
  }

  /// 3 層並列（Changes 用——操作ガター情報を左面へ転写し、左右へ選択属性を付与する）。
  static func stagedLayeredSide(
    _ layers: LayeredCorrespondence, old: Side, new: Side, folds: [DiffFolds.Fold] = [],
    stage: DiffStage.Context
  ) -> StagedSide {
    guard case .layered(let stagedValid, let unstagedValid) = stage.mode else {
      let plain = layeredSide(layers, old: old, new: new, folds: folds)
      return StagedSide(left: plain.left, right: plain.right, actions: [])
    }
    var builder = LayeredSideBuilder(
      layers, old: old, new: new,
      stage: LayeredStage(
        stagedValid: stagedValid, unstagedValid: unstagedValid, selection: stage.selection),
      stagedStyles: .forTwoWay(.staged))
    return builder.build(folds: folds)
  }

  struct LayeredStage {
    let stagedValid: DiffStage.ValidLines
    let unstagedValid: DiffStage.ValidLines
    let selection: DiffLineSelection?

    /// 操作できる行が無い。
    static let unavailable = LayeredStage(
      stagedValid: .unavailable, unstagedValid: .unavailable, selection: nil)
  }

  // MARK: - 3 層インライン統一ビルダー

  private struct LayeredInlineBuilder {
    let layers: LayeredCorrespondence
    let stage: LayeredStage
    /// 重なりの外の、ステージ済みの行の型（操作の無い並びでは、未ステージの行と分けない）。
    let stagedStyles: RowStyles
    var builder: StageGutterBuilder
    var insertions = InsertionWriter()
    var spans: SpanWriter

    init(
      _ layers: LayeredCorrespondence, limit: Int, stage: LayeredStage, stagedStyles: RowStyles
    ) {
      self.layers = layers
      self.stage = stage
      self.stagedStyles = stagedStyles
      self.builder = StageGutterBuilder(
        selection: stage.selection, hunks: layers.segments.count)
      self.spans = SpanWriter(limit: limit, hunks: layers.segments.count)
    }

    mutating func build(folds: [DiffFolds.Fold]) -> StagedInline {
      var oldNext = 0
      var newNext = 0
      for seg in layers.segments {
        if seg.worktree.lowerBound > newNext {
          spans.emit(newNext, otherNumber: oldNext + 1)
        }
        switch seg.kind {
        case .staged:
          appendNonOverlap(
            StageHunkMap(
              bucket: .staged, valid: stage.stagedValid,
              blocks: layers.staged.blocks(in: LineHunk(old: seg.head, new: seg.index)),
              display: (seg.head, seg.worktree)),
            styles: stagedStyles)
        case .unstaged:
          appendNonOverlap(
            StageHunkMap(
              bucket: .unstaged, valid: stage.unstagedValid,
              blocks: layers.unstaged.blocks(in: LineHunk(old: seg.index, new: seg.worktree)),
              display: (seg.head, seg.worktree)),
            styles: .forTwoWay(.unstaged))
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
        actions: builder.actions)
    }

    private mutating func appendNonOverlap(_ map: StageHunkMap, styles: RowStyles) {
      builder.appendInlineHunk(
        map, styles: styles, source: 0, insertions: &insertions, spans: &spans)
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
        appendStagedContext(hPos..<hunk.oldLines.lowerBound, boundary: boundary)
        appendStagedHunk(hunk, boundary: boundary)
        hPos = hunk.oldLines.upperBound
      }
      appendStagedContext(hPos..<seg.head.upperBound, boundary: boundary)
    }

    private mutating func appendStagedContext(_ lines: Range<Int>, boundary: Int) {
      insertions.appendLines(
        at: boundary,
        lines.map {
          InsertedLine(line: $0, source: 0, showsNumber: true, style: DiffStyle.stepStagedContext)
        })
    }

    private mutating func appendStagedHunk(_ hunk: LineHunk, boundary: Int) {
      let map = StageHunkMap(
        bucket: .staged, valid: stage.stagedValid, blocks: layers.staged.blocks(in: hunk))
      var state = builder.beginHunk(map)
      for block in map.blocks {
        switch block {
        case .pairs(let old, let new):
          for (old, new) in zip(old, new) {
            appendStagedLine(
              InsertedLine(line: old, source: 0, style: DiffStyle.stepStagedModified),
              map.row(old: old, new: new), boundary: boundary, state: &state)
          }
        case .remainder(let rest):
          for line in rest.oldLines {
            appendStagedLine(
              InsertedLine(line: line, source: 0, style: DiffStyle.stepStagedRemoved),
              map.row(old: line), boundary: boundary, state: &state)
          }
          for line in rest.newLines {
            appendStagedLine(
              InsertedLine(
                line: line, source: 1, showsNumber: false, style: DiffStyle.stepStagedAdded),
              map.row(new: line), boundary: boundary, state: &state)
          }
        }
      }
    }

    private mutating func appendStagedLine(
      _ line: InsertedLine, _ row: DiffLineSelection.SelectableRow?, boundary: Int,
      state: inout StageHunkState
    ) {
      let row = builder.inlineRowState(row, bucket: .staged, state: &state)
      var line = line
      line.override = row.override
      line.gutterFill = row.gutter.fill
      line.gutterButtons = row.gutter.buttons
      line.numberSelectGroup = row.gutter.selectGroup
      insertions.appendLine(at: boundary, line)
    }

    private mutating func appendUnstagedStep(_ seg: DiffLayers.Segment, hunks: [LineHunk]) {
      var wPos = seg.worktree.lowerBound
      for hunk in hunks {
        if hunk.newLines.lowerBound > wPos {
          spans.emit(wPos, style: DiffStyle.stepUnstagedContext)
        }
        let map = StageHunkMap(
          bucket: .unstaged, valid: stage.unstagedValid, blocks: layers.unstaged.blocks(in: hunk))
        builder.appendInlineHunk(
          map, styles: .overlapUnstaged, source: 1, insertions: &insertions, spans: &spans)
        wPos = hunk.newLines.upperBound
      }
      if seg.worktree.upperBound > wPos {
        spans.emit(wPos, style: DiffStyle.stepUnstagedContext)
      }
    }
  }
}
