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
    _ hunks: [LineHunk], new: Side, folds: [DiffFolds.Fold] = [], stage: DiffStage.Context
  ) -> StagedInline {
    guard case .twoWay(let bucket, let valid) = stage.mode else {
      return StagedInline(rows: inline(hunks, new: new, folds: folds), actions: [])
    }
    var builder = StageGutterBuilder(selection: stage.selection)
    var insertions = StageInsertionWriter()
    var spans = StageSpanWriter(limit: new.lines)
    let styles = StageRowStyles.forTwoWay(bucket)
    var oldNext = 0
    var newNext = 0
    for hunk in hunks {
      if hunk.newLines.lowerBound > newNext {
        spans.emit(newNext, otherNumber: oldNext + 1)
      }
      let mapped = StageHunkMap(
        bucket: bucket, valid: valid, oldDisplay: hunk.oldLines, newDisplay: hunk.newLines)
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
    _ hunks: [LineHunk], old: Side, new: Side, folds: [DiffFolds.Fold] = [],
    stage: DiffStage.Context
  ) -> StagedSide {
    guard case .twoWay(let bucket, let valid) = stage.mode else {
      let plain = side(hunks, old: old, new: new, folds: folds)
      return StagedSide(left: plain.left, right: plain.right, actions: [])
    }
    var builder = StageGutterBuilder(selection: stage.selection)
    var left = StageSideWriter(limit: old.lines)
    var right = StageSideWriter(limit: new.lines)
    let styles = StageRowStyles.forTwoWay(bucket)
    for hunk in hunks {
      let mapped = StageHunkMap(
        bucket: bucket, valid: valid, oldDisplay: hunk.oldLines, newDisplay: hunk.newLines)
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
}

/// ハンク列を上から辿り、ガター塗り・ボタン配置・アクション列を組み立てるビルダー。
struct StageGutterBuilder {
  let selection: DiffLineSelection?
  private(set) var actions: [DiffStageAction] = []
  private var placedSelectionButtons = false

  init(selection: DiffLineSelection?) {
    self.selection = selection
  }

  /// インライン 1 ハンク（`old` は差し込み、`new` は文書行）を積む。
  mutating func appendInlineHunk(
    _ map: StageHunkMap, styles: StageRowStyles, source: Int,
    insertions: inout StageInsertionWriter, spans: inout StageSpanWriter
  ) {
    var state = beginHunk(map)
    if !map.oldDisplay.isEmpty {
      var removed: [InsertedLine] = []
      removed.reserveCapacity(map.oldDisplay.count)
      for k in 0..<map.oldDisplay.count {
        let model = map.oldModel.lowerBound + k
        let row = inlineRowState(side: .old, modelLine: model, map: map, state: &state)
        removed.append(
          InsertedLine(
            line: map.oldDisplay.lowerBound + k, source: source, showsNumber: source == 0,
            style: styles.removed, override: row.override, gutterFill: row.gutter.fill,
            gutterButtons: row.gutter.buttons, numberSelectGroup: row.gutter.selectGroup))
      }
      insertions.appendLines(at: map.newDisplay.lowerBound, removed)
    }
    for k in 0..<map.newDisplay.count {
      let model = map.newModel.lowerBound + k
      let row = inlineRowState(side: .new, modelLine: model, map: map, state: &state)
      spans.emit(
        map.newDisplay.lowerBound + k, style: styles.added, override: row.override,
        gutter: row.gutter)
    }
  }

  /// 並列 1 ハンク（左は文書行＋詰め物、右は文書行＋詰め物）を積む。
  mutating func appendSideDocumentHunk(
    _ map: StageHunkMap, styles: StageRowStyles,
    left: inout StageSideWriter, right: inout StageSideWriter
  ) {
    var state = beginHunk(map)
    let count = max(map.oldDisplay.count, map.newDisplay.count)
    for k in 0..<count {
      let row = sideRowState(k: k, map: map, state: &state)
      if k < map.oldDisplay.count {
        left.spans.emit(
          map.oldDisplay.lowerBound + k, style: styles.removed, override: row.leftOverride,
          gutter: StageGutterAttrs(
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
          gutter: StageGutterAttrs(selectGroup: row.rightSelectGroup))
      } else {
        right.insertions.appendLine(
          at: map.newDisplay.upperBound, InsertedLine(style: styles.pad))
      }
    }
  }

  // MARK: - 共通の行状態計算（3 層 `.overlap` からも利用）

  struct HunkState {
    let validSelection: LinePatch.Selection?
    let intersects: Bool
    var placedNormalButton = false
  }

  struct InlineRow {
    let override: Int?
    let gutter: StageGutterAttrs
  }

  struct SideRow {
    let leftOverride: Int?
    let leftSelectGroup: Int?
    let rightOverride: Int?
    let rightSelectGroup: Int?
    let gutterFill: Int?
    let gutterButtons: GutterButtons?
  }

  func beginHunk(_ map: StageHunkMap) -> HunkState {
    let validSel = DiffStage.validSelection(
      old: map.oldModel, new: map.newModel, valid: map.valid)
    let intersects = DiffStage.intersects(
      selection: selection, bucket: map.bucket, old: map.oldModel, new: map.newModel,
      valid: map.valid)
    return HunkState(validSelection: validSel, intersects: intersects)
  }

  mutating func inlineRowState(
    side: DiffLineSide, modelLine: Int, map: StageHunkMap, state: inout HunkState
  ) -> InlineRow {
    let isValid = side == .old ? map.valid.isValidOld(modelLine) : map.valid.isValidNew(modelLine)
    let selected = isValid && isSelected(side, modelLine, bucket: map.bucket)
    let fill = gutterFill(isValid: isValid, isSelected: selected, bucket: map.bucket)
    let buttons = gutterButtons(
      isValid: isValid, isSelected: selected, bucket: map.bucket, state: &state)
    return InlineRow(
      override: selected ? DiffStyle.selectedOverride : nil,
      gutter: StageGutterAttrs(
        fill: fill, buttons: buttons, selectGroup: isValid ? map.bucket.rawValue : nil))
  }

  mutating func sideRowState(k: Int, map: StageHunkMap, state: inout HunkState) -> SideRow {
    let hasOld = k < map.oldDisplay.count
    let hasNew = k < map.newDisplay.count
    let oldModel = map.oldModel.lowerBound + k
    let newModel = map.newModel.lowerBound + k
    let oldValid = hasOld && map.valid.isValidOld(oldModel)
    let newValid = hasNew && map.valid.isValidNew(newModel)
    let oldSelected = oldValid && isSelected(.old, oldModel, bucket: map.bucket)
    let newSelected = newValid && isSelected(.new, newModel, bucket: map.bucket)
    let anyValid = oldValid || newValid
    let anySelected = oldSelected || newSelected
    return SideRow(
      leftOverride: oldSelected ? DiffStyle.selectedOverride : nil,
      leftSelectGroup: oldValid ? map.bucket.rawValue : nil,
      rightOverride: newSelected ? DiffStyle.selectedOverride : nil,
      rightSelectGroup: newValid ? map.bucket.rawValue : nil,
      gutterFill: gutterFill(isValid: anyValid, isSelected: anySelected, bucket: map.bucket),
      gutterButtons: gutterButtons(
        isValid: anyValid, isSelected: anySelected, bucket: map.bucket, state: &state))
  }

  private func isSelected(_ side: DiffLineSide, _ line: Int, bucket: DiffStageBucket) -> Bool {
    guard let selection, selection.bucket == bucket else { return false }
    return selection.contains(.init(side: side, line: line))
  }

  private func gutterFill(isValid: Bool, isSelected: Bool, bucket: DiffStageBucket) -> Int? {
    if isSelected { return DiffActionGutter.selectedFill }
    if isValid && bucket == .staged { return DiffActionGutter.stagedFill }
    return nil
  }

  private mutating func gutterButtons(
    isValid: Bool, isSelected: Bool, bucket: DiffStageBucket, state: inout HunkState
  ) -> GutterButtons? {
    guard let validSelection = state.validSelection else { return nil }
    if state.intersects {
      guard isSelected, !placedSelectionButtons, let selection, !selection.isEmpty,
        selection.bucket == bucket
      else { return nil }
      placedSelectionButtons = true
      return makeButtons(for: bucket, selection: selection.patchSelection, isSelectedLines: true)
    }
    guard isValid, !state.placedNormalButton else { return nil }
    state.placedNormalButton = true
    return makeButtons(for: bucket, selection: validSelection, isSelectedLines: false)
  }

  private mutating func makeButtons(
    for bucket: DiffStageBucket, selection: LinePatch.Selection, isSelectedLines: Bool
  ) -> GutterButtons {
    let count = selection.oldLines.count + selection.newLines.count
    switch bucket {
    case .unstaged:
      let discardId = appendAction(
        DiffStageAction(
          bucket: .unstaged, operation: .discard, selection: selection,
          isSelectedLines: isSelectedLines, lineCount: count))
      let stageId = appendAction(
        DiffStageAction(
          bucket: .unstaged, operation: .stage, selection: selection,
          isSelectedLines: isSelectedLines, lineCount: count))
      return GutterButtons(
        leading: GutterButton(id: discardId, style: DiffActionGutter.discard),
        trailing: GutterButton(
          id: stageId,
          style: isSelectedLines ? DiffActionGutter.stageSelected : DiffActionGutter.stage))
    case .staged:
      let unstageId = appendAction(
        DiffStageAction(
          bucket: .staged, operation: .unstage, selection: selection,
          isSelectedLines: isSelectedLines, lineCount: count))
      return GutterButtons(
        leading: nil,
        trailing: GutterButton(
          id: unstageId,
          style: isSelectedLines ? DiffActionGutter.unstageSelected : DiffActionGutter.unstage))
    }
  }

  private mutating func appendAction(_ action: DiffStageAction) -> Int {
    let id = actions.count
    actions.append(action)
    return id
  }
}
