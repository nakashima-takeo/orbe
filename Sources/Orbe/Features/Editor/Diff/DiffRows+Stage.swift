import Foundation
import OrbeEditorCore

/// Changes 差分のガター塗り・ボタン・行番号選択属性を伴う 2 層並び構築と共通ビルダー。
extension DiffRows {
  /// ステージ付きインライン並び（行の並びとガターボタン ID → 操作の対応列）。
  struct StagedInline {
    let rows: SurfaceRows
    let actions: [DiffStageAction]
  }

  /// ステージ付き並列並び（左右の行の並びとガターボタン ID → 操作の対応列）。
  struct StagedSide {
    let left: SurfaceRows
    let right: SurfaceRows
    let actions: [DiffStageAction]
  }

  /// 2 層インライン（Changes 用——操作ガターと行番号選択属性を付与する）。
  static func stagedInline(
    _ lines: LineCorrespondence, new: Side, folds: [DiffFolds.Fold] = [], stage: DiffStage.Context
  ) -> StagedInline {
    guard case .twoWay(let bucket, let valid) = stage.mode else {
      return StagedInline(rows: inline(lines, new: new, folds: folds), actions: [])
    }
    var builder = StageGutterBuilder(selection: stage.selection)
    var insertions = InsertionWriter()
    var spans = SpanWriter(limit: new.lines)
    let styles = RowStyles.forTwoWay(bucket)
    var oldNext = 0
    var newNext = 0
    for hunk in lines.hunks {
      if hunk.newLines.lowerBound > newNext {
        spans.emit(newNext, otherNumber: oldNext + 1)
      }
      let mapped = StageHunkMap(
        bucket: bucket, valid: valid, lines: lines, oldDisplay: hunk.oldLines,
        newDisplay: hunk.newLines)
      builder.appendInlineHunk(
        mapped, styles: styles, source: 0, insertions: &insertions, spans: &spans)
      oldNext = hunk.oldLines.upperBound
      newNext = hunk.newLines.upperBound
    }
    if newNext < new.lines { spans.emit(newNext, otherNumber: oldNext + 1) }
    return StagedInline(
      rows: SurfaceRows(
        insertions: insertions.finish(), spans: spans.items, folds: folds.map(\.new)),
      actions: builder.actions)
  }

  /// 2 層並列（Changes 用——操作ガター情報を左面へ転写し、左右へ選択属性を付与する）。
  static func stagedSide(
    _ lines: LineCorrespondence, old: Side, new: Side, folds: [DiffFolds.Fold] = [],
    stage: DiffStage.Context
  ) -> StagedSide {
    guard case .twoWay(let bucket, let valid) = stage.mode else {
      let plain = side(lines, old: old, new: new, folds: folds)
      return StagedSide(left: plain.left, right: plain.right, actions: [])
    }
    var builder = StageGutterBuilder(selection: stage.selection)
    var left = SideWriter(limit: old.lines)
    var right = SideWriter(limit: new.lines)
    let styles = RowStyles.forTwoWay(bucket)
    for hunk in lines.hunks {
      let mapped = StageHunkMap(
        bucket: bucket, valid: valid, lines: lines, oldDisplay: hunk.oldLines,
        newDisplay: hunk.newLines)
      builder.appendSideDocumentHunk(mapped, styles: styles, left: &left, right: &right)
      left.spans.emit(hunk.oldLines.upperBound)
      right.spans.emit(hunk.newLines.upperBound)
    }
    return StagedSide(
      left: SurfaceRows(
        insertions: left.insertions.finish(), spans: left.spans.items, folds: folds.map(\.old)),
      right: SurfaceRows(
        insertions: right.insertions.finish(), spans: right.spans.items, folds: folds.map(\.new)),
      actions: builder.actions)
  }

  /// ハンク列を上から辿り、ガター塗り・ボタン配置・アクション列を組み立てるビルダー。
  struct StageGutterBuilder {
    let selection: DiffLineSelection?
    private(set) var actions: [DiffStageAction] = []
    private var placedSelectionButtons = false

    init(selection: DiffLineSelection?) {
      self.selection = selection
    }

    /// 並列 1 ハンク（左は文書行＋詰め物、右は文書行＋詰め物）を積む。
    mutating func appendSideDocumentHunk(
      _ map: StageHunkMap, styles: RowStyles,
      left: inout SideWriter, right: inout SideWriter
    ) {
      var state = beginHunk(map)
      if !state.intersects {
        emitNonIntersectingSideLeftDocument(
          map, style: styles.removed, state: &state, spans: &left.spans)
        emitNonIntersectingSideLeftPads(
          map, style: styles.pad, boundary: map.oldDisplay.upperBound, state: &state,
          insertions: &left.insertions)
        emitNonIntersectingSideRightDocument(
          map, style: styles.added, state: state, spans: &right.spans)
        right.insertions.appendPads(
          at: map.newDisplay.upperBound, count: map.oldDisplay.count - map.newDisplay.count,
          style: styles.pad)
        return
      }
      let count = max(map.oldDisplay.count, map.newDisplay.count)
      for k in 0..<count {
        let row = sideRowState(k: k, map: map, state: &state)
        if k < map.oldDisplay.count {
          left.spans.emit(
            map.oldDisplay.lowerBound + k, style: styles.removed, override: row.leftOverride,
            gutter: GutterAttrs(
              fill: row.gutterFill, buttons: row.gutterButtons, selectGroup: row.leftSelectGroup))
        } else {
          left.insertions.appendLine(
            at: map.oldDisplay.upperBound,
            InsertedLine(
              style: styles.pad, gutterFill: row.gutterFill, gutterButtons: row.gutterButtons))
        }
        if k < map.newDisplay.count {
          right.spans.emit(
            map.newDisplay.lowerBound + k, style: styles.added, override: row.rightOverride,
            gutter: GutterAttrs(selectGroup: row.rightSelectGroup))
        } else {
          right.insertions.appendLine(
            at: map.newDisplay.upperBound, InsertedLine(style: styles.pad))
        }
      }
    }

    // MARK: - 共通の行状態計算（3 層 `.overlap` からも利用）

    func beginHunk(_ map: StageHunkMap) -> StageHunkState {
      let valid = LineHunk(
        old: map.valid.validOld(map.oldModel), new: map.valid.validNew(map.newModel))
      return StageHunkState(
        validOld: valid.oldLines, validNew: valid.newLines,
        lineCount: valid.oldLines.count + valid.newLines.count - map.lines.pairCount(in: valid),
        intersects: DiffStage.intersects(
          selection: selection, bucket: map.bucket, old: map.oldModel, new: map.newModel,
          valid: map.valid))
    }

    /// 非交差並列左面文書行の区間を境界点（高々 3 回）だけで O(1) 出力する。
    mutating func emitNonIntersectingSideLeftDocument(
      _ map: StageHunkMap, style: Int, state: inout StageHunkState, spans: inout SpanWriter
    ) {
      let oldCount = map.oldDisplay.count
      guard oldCount > 0 else { return }
      let oldValid = state.validOld.count
      let anyValid = max(oldValid, state.validNew.count)
      var points: [Int] = [0]
      if oldValid > 0, oldValid < oldCount { points.append(oldValid) }
      if anyValid > oldValid, anyValid < oldCount { points.append(anyValid) }
      for k in points {
        let isOldValid = k < oldValid
        let isAnyValid = k < anyValid
        let fill = gutterFill(isValid: isAnyValid, isSelected: false, bucket: map.bucket)
        let buttons = gutterButtons(
          isValid: isAnyValid, isSelected: false, bucket: map.bucket, state: &state)
        spans.emit(
          map.oldDisplay.lowerBound + k, style: style,
          gutter: GutterAttrs(
            fill: fill, buttons: buttons, selectGroup: isOldValid ? map.bucket.rawValue : nil))
      }
    }

    /// 非交差並列左面詰め物（`newDisplay.count > oldDisplay.count`）をまとめて積む。
    mutating func emitNonIntersectingSideLeftPads(
      _ map: StageHunkMap, style: Int, boundary: Int, state: inout StageHunkState,
      insertions: inout InsertionWriter
    ) {
      let padCount = map.newDisplay.count - map.oldDisplay.count
      guard padCount > 0 else { return }
      let validPads = max(0, state.validNew.count - map.oldDisplay.count)
      let invalidPads = padCount - validPads
      if validPads > 0 {
        let fill = gutterFill(isValid: true, isSelected: false, bucket: map.bucket)
        if let buttons = gutterButtons(
          isValid: true, isSelected: false, bucket: map.bucket, state: &state)
        {
          insertions.appendLine(
            at: boundary, InsertedLine(style: style, gutterFill: fill, gutterButtons: buttons))
          insertions.appendPads(
            at: boundary, count: validPads - 1, style: style, gutterFill: fill)
        } else {
          insertions.appendPads(at: boundary, count: validPads, style: style, gutterFill: fill)
        }
      }
      insertions.appendPads(at: boundary, count: invalidPads, style: style)
    }

    /// 非交差並列右面文書行の区間を境界点（高々 2 回）だけで O(1) 出力する。
    func emitNonIntersectingSideRightDocument(
      _ map: StageHunkMap, style: Int, state: StageHunkState, spans: inout SpanWriter
    ) {
      let newCount = map.newDisplay.count
      guard newCount > 0 else { return }
      let newValid = state.validNew.count
      if newValid > 0 {
        spans.emit(
          map.newDisplay.lowerBound, style: style,
          gutter: GutterAttrs(selectGroup: map.bucket.rawValue))
      }
      if newValid < newCount {
        spans.emit(map.newDisplay.lowerBound + newValid, style: style)
      }
    }

    /// 1 行の状態。`row` は、その行で選べるもの（操作できない行なら nil）。
    mutating func inlineRowState(
      _ row: DiffLineSelection.SelectableRow?, bucket: DiffStageBucket,
      state: inout StageHunkState
    ) -> StageInlineRow {
      let isValid = row != nil
      let selected = state.intersects && isSelected(row, bucket: bucket)
      let fill = gutterFill(isValid: isValid, isSelected: selected, bucket: bucket)
      let buttons = gutterButtons(
        isValid: isValid, isSelected: selected, bucket: bucket, state: &state)
      return StageInlineRow(
        override: selected ? DiffStyle.selectedOverride : nil,
        gutter: GutterAttrs(
          fill: fill, buttons: buttons, selectGroup: isValid ? bucket.rawValue : nil))
    }

    mutating func sideRowState(
      k: Int, map: StageHunkMap, state: inout StageHunkState
    ) -> StageSideRow {
      let old = k < map.oldDisplay.count ? map.row(old: map.oldModel.lowerBound + k) : nil
      let new = k < map.newDisplay.count ? map.row(new: map.newModel.lowerBound + k) : nil
      let oldSelected = state.intersects && isSelected(old, bucket: map.bucket)
      let newSelected = state.intersects && isSelected(new, bucket: map.bucket)
      let anyValid = old != nil || new != nil
      let anySelected = oldSelected || newSelected
      return StageSideRow(
        leftOverride: oldSelected ? DiffStyle.selectedOverride : nil,
        leftSelectGroup: old != nil ? map.bucket.rawValue : nil,
        rightOverride: newSelected ? DiffStyle.selectedOverride : nil,
        rightSelectGroup: new != nil ? map.bucket.rawValue : nil,
        gutterFill: gutterFill(isValid: anyValid, isSelected: anySelected, bucket: map.bucket),
        gutterButtons: gutterButtons(
          isValid: anyValid, isSelected: anySelected, bucket: map.bucket, state: &state))
    }

    private func isSelected(
      _ row: DiffLineSelection.SelectableRow?, bucket: DiffStageBucket
    ) -> Bool {
      guard let row, let selection, selection.bucket == bucket else { return false }
      return selection.contains(row)
    }

    private func gutterFill(isValid: Bool, isSelected: Bool, bucket: DiffStageBucket) -> Int? {
      if isSelected { return DiffActionGutter.selectedFill }
      if isValid && bucket == .staged { return DiffActionGutter.stagedFill }
      return nil
    }

    private mutating func gutterButtons(
      isValid: Bool, isSelected: Bool, bucket: DiffStageBucket, state: inout StageHunkState
    ) -> GutterButtons? {
      guard state.hasValidLines else { return nil }
      if state.intersects {
        guard isSelected, !placedSelectionButtons, let selection, !selection.isEmpty,
          selection.bucket == bucket
        else { return nil }
        placedSelectionButtons = true
        return makeSelectionButtons(for: bucket, selection: selection)
      }
      guard isValid, !state.placedNormalButton else { return nil }
      state.placedNormalButton = true
      return makeHunkButtons(for: bucket, state)
    }

    private mutating func makeHunkButtons(
      for bucket: DiffStageBucket, _ state: StageHunkState
    ) -> GutterButtons {
      let action = { (operation: DiffStageAction.Operation) in
        DiffStageAction(
          bucket: bucket, operation: operation, oldRange: state.validOld, newRange: state.validNew,
          lineCount: state.lineCount)
      }
      switch bucket {
      case .unstaged:
        let discardId = appendAction(action(.discard))
        let stageId = appendAction(action(.stage))
        return GutterButtons(
          leading: GutterButton(id: discardId, style: DiffActionGutter.discard),
          trailing: GutterButton(id: stageId, style: DiffActionGutter.stage))
      case .staged:
        let unstageId = appendAction(action(.unstage))
        return GutterButtons(
          leading: nil,
          trailing: GutterButton(id: unstageId, style: DiffActionGutter.unstage))
      }
    }

    private mutating func makeSelectionButtons(
      for bucket: DiffStageBucket, selection: DiffLineSelection
    ) -> GutterButtons {
      switch bucket {
      case .unstaged:
        let discardId = appendAction(
          DiffStageAction(bucket: .unstaged, operation: .discard, selection: selection))
        let stageId = appendAction(
          DiffStageAction(bucket: .unstaged, operation: .stage, selection: selection))
        return GutterButtons(
          leading: GutterButton(id: discardId, style: DiffActionGutter.discard),
          trailing: GutterButton(id: stageId, style: DiffActionGutter.stageSelected))
      case .staged:
        let unstageId = appendAction(
          DiffStageAction(bucket: .staged, operation: .unstage, selection: selection))
        return GutterButtons(
          leading: nil,
          trailing: GutterButton(id: unstageId, style: DiffActionGutter.unstage))
      }
    }

    private mutating func appendAction(_ action: DiffStageAction) -> Int {
      let id = actions.count
      actions.append(action)
      return id
    }
  }
}
