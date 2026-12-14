import Foundation
import OrbeEditorCore

/// Changes 差分のガター塗り・ボタン・行番号選択属性を伴う 3 層並び構築。
extension DiffRows {
  /// 3 層インライン（Changes 用——操作ガターと行番号選択属性を付与する）。
  static func stagedLayeredInline(
    _ segments: [DiffLayers.Segment], new: Side, folds: [DiffFolds.Fold] = [],
    stage: DiffStage.Context
  ) -> StagedInline {
    guard case .layered(let stagedValid, let unstagedValid) = stage.mode else {
      return StagedInline(rows: layeredInline(segments, new: new, folds: folds), actions: [])
    }
    var emitter = LayeredInlineEmitter(
      limit: new.lines, stagedValid: stagedValid, unstagedValid: unstagedValid,
      selection: stage.selection)
    return emitter.build(segments, folds: folds)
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
    var emitter = LayeredSideEmitter(
      oldLimit: old.lines, newLimit: new.lines, stagedValid: stagedValid,
      unstagedValid: unstagedValid, selection: stage.selection)
    return emitter.build(segments, folds: folds)
  }
}

/// 3 層インラインのステージ付き行ビルダー。
private struct LayeredInlineEmitter {
  let stagedValid: DiffStage.ValidLines
  let unstagedValid: DiffStage.ValidLines
  var builder: StageGutterBuilder
  var insertions = StageInsertionWriter()
  var spans: StageSpanWriter

  init(
    limit: Int, stagedValid: DiffStage.ValidLines, unstagedValid: DiffStage.ValidLines,
    selection: DiffLineSelection?
  ) {
    self.stagedValid = stagedValid
    self.unstagedValid = unstagedValid
    builder = StageGutterBuilder(selection: selection)
    spans = StageSpanWriter(limit: limit)
  }

  mutating func build(_ segments: [DiffLayers.Segment], folds: [DiffFolds.Fold])
    -> DiffRows.StagedInline
  {
    var oldNext = 0
    var newNext = 0
    for seg in segments {
      if seg.worktree.lowerBound > newNext {
        spans.emit(newNext, otherNumber: oldNext + 1)
      }
      switch seg.kind {
      case .staged:
        let map = StageHunkMap(
          bucket: .staged, valid: stagedValid, oldDisplay: seg.head, newDisplay: seg.worktree,
          model: (seg.head, seg.index))
        builder.appendInlineHunk(
          map, styles: .forTwoWay(.staged), source: 0, insertions: &insertions, spans: &spans)
      case .unstaged:
        let map = StageHunkMap(
          bucket: .unstaged, valid: unstagedValid, oldDisplay: seg.head, newDisplay: seg.worktree,
          model: (seg.index, seg.worktree))
        builder.appendInlineHunk(
          map, styles: .forTwoWay(.unstaged), source: 0, insertions: &insertions, spans: &spans)
      case .overlap(let sHunks, let uHunks):
        appendOverlap(seg, staged: sHunks, unstaged: uHunks)
      }
      oldNext = seg.head.upperBound
      newNext = seg.worktree.upperBound
    }
    if newNext < spans.limit { spans.emit(newNext, otherNumber: oldNext + 1) }
    return DiffRows.StagedInline(
      rows: SurfaceRows(
        insertions: insertions.finish(), spans: spans.items, folds: folds.map(\.new)),
      actions: builder.actions)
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
            InsertedLine(line: $0, source: 0, showsNumber: true, style: DiffStyle.stepStagedContext)
          })
      }
      let map = StageHunkMap(
        bucket: .staged, valid: stagedValid, oldDisplay: hunk.oldLines, newDisplay: hunk.newLines)
      var state = builder.beginHunk(map)
      for line in hunk.oldLines {
        let row = builder.inlineRowState(side: .old, modelLine: line, map: map, state: &state)
        insertions.appendLine(
          at: boundary,
          InsertedLine(
            line: line, source: 0, showsNumber: true, style: DiffStyle.stepStagedRemoved,
            override: row.override, gutterFill: row.gutter.fill,
            gutterButtons: row.gutter.buttons, numberSelectGroup: row.gutter.selectGroup))
      }
      for line in hunk.newLines {
        let row = builder.inlineRowState(side: .new, modelLine: line, map: map, state: &state)
        insertions.appendLine(
          at: boundary,
          InsertedLine(
            line: line, source: 1, showsNumber: false, style: DiffStyle.stepStagedAdded,
            override: row.override, gutterFill: row.gutter.fill,
            gutterButtons: row.gutter.buttons, numberSelectGroup: row.gutter.selectGroup))
      }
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

  private mutating func appendUnstagedStep(_ seg: DiffLayers.Segment, hunks: [LineHunk]) {
    var wPos = seg.worktree.lowerBound
    for hunk in hunks {
      if hunk.newLines.lowerBound > wPos {
        spans.emit(wPos, style: DiffStyle.stepUnstagedContext)
      }
      let map = StageHunkMap(
        bucket: .unstaged, valid: unstagedValid, oldDisplay: hunk.oldLines,
        newDisplay: hunk.newLines)
      builder.appendInlineHunk(
        map, styles: .overlapUnstaged, source: 1, insertions: &insertions, spans: &spans)
      wPos = hunk.newLines.upperBound
    }
    if seg.worktree.upperBound > wPos {
      spans.emit(wPos, style: DiffStyle.stepUnstagedContext)
    }
  }
}

/// 3 層並列のステージ付き行ビルダー。
private struct LayeredSideEmitter {
  let stagedValid: DiffStage.ValidLines
  let unstagedValid: DiffStage.ValidLines
  var builder: StageGutterBuilder
  var left: StageSideWriter
  var right: StageSideWriter

  init(
    oldLimit: Int, newLimit: Int, stagedValid: DiffStage.ValidLines,
    unstagedValid: DiffStage.ValidLines, selection: DiffLineSelection?
  ) {
    self.stagedValid = stagedValid
    self.unstagedValid = unstagedValid
    builder = StageGutterBuilder(selection: selection)
    left = StageSideWriter(limit: oldLimit)
    right = StageSideWriter(limit: newLimit)
  }

  mutating func build(_ segments: [DiffLayers.Segment], folds: [DiffFolds.Fold])
    -> DiffRows.StagedSide
  {
    for seg in segments {
      switch seg.kind {
      case .staged:
        let map = StageHunkMap(
          bucket: .staged, valid: stagedValid, oldDisplay: seg.head, newDisplay: seg.worktree,
          model: (seg.head, seg.index))
        builder.appendSideDocumentHunk(
          map, styles: .forTwoWay(.staged), left: &left, right: &right)
      case .unstaged:
        let map = StageHunkMap(
          bucket: .unstaged, valid: unstagedValid, oldDisplay: seg.head, newDisplay: seg.worktree,
          model: (seg.index, seg.worktree))
        builder.appendSideDocumentHunk(
          map, styles: .forTwoWay(.unstaged), left: &left, right: &right)
      case .overlap(let sHunks, let uHunks):
        appendOverlap(seg, staged: sHunks, unstaged: uHunks)
      }
      left.spans.emit(seg.head.upperBound)
      right.spans.emit(seg.worktree.upperBound)
    }
    return DiffRows.StagedSide(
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
    let map = StageHunkMap(
      bucket: .staged, valid: stagedValid, oldDisplay: hunk.oldLines, newDisplay: hunk.newLines)
    var state = builder.beginHunk(map)
    let count = max(hunk.oldLines.count, hunk.newLines.count)
    for k in 0..<count {
      let row = builder.sideRowState(k: k, map: map, state: &state)
      if k < hunk.oldLines.count {
        left.spans.emit(
          hunk.oldLines.lowerBound + k, style: DiffStyle.stepStagedRemoved,
          override: row.leftOverride,
          gutter: StageGutterAttrs(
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
    let map = StageHunkMap(
      bucket: .unstaged, valid: unstagedValid, oldDisplay: hunk.oldLines,
      newDisplay: hunk.newLines)
    var state = builder.beginHunk(map)
    let count = max(hunk.oldLines.count, hunk.newLines.count)
    for k in 0..<count {
      let row = builder.sideRowState(k: k, map: map, state: &state)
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
          gutter: StageGutterAttrs(selectGroup: row.rightSelectGroup))
      } else {
        right.insertions.appendLine(
          at: hunk.newLines.upperBound, InsertedLine(style: DiffStyle.stepUnstagedPad))
      }
    }
  }
}
