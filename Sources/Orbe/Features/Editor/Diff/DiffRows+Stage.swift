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
    var builder = StageGutterBuilder(selection: stage.selection, hunks: lines.hunks.count)
    var insertions = InsertionWriter()
    var spans = SpanWriter(limit: new.lines, hunks: lines.hunks.count)
    let styles = RowStyles.forTwoWay(bucket)
    var oldNext = 0
    var newNext = 0
    for blocks in lines.changes {
      let hunk = blocks.hunk
      if hunk.newLines.lowerBound > newNext {
        spans.emit(newNext, otherNumber: oldNext + 1)
      }
      builder.appendInlineHunk(
        StageHunkMap(bucket: bucket, valid: valid, blocks: blocks), styles: styles, source: 0,
        insertions: &insertions, spans: &spans)
      oldNext = hunk.oldLines.upperBound
      newNext = hunk.newLines.upperBound
    }
    if newNext < new.lines { spans.emit(newNext, otherNumber: oldNext + 1) }
    return StagedInline(
      rows: SurfaceRows(
        insertions: insertions.finish(), spans: spans.items, folds: folds.map(\.new)),
      actions: builder.actions)
  }

  /// 2 層並列の左（古い側）と右（新しい側）——操作ガター情報は左面へ転写し、左右へ選択属性を付与する。文脈は両側とも型なし。変更区間の
  /// 中は、まとまり（→ `LineCorrespondence.Block`）ごとに両側の行を同じ段から並べ、左は型「削除」、右は型「追加」で、行の少ない側の
  /// まとまりの後ろに詰め物（何も指さない差し込み・型「詰め物」）を置く。畳み（`folds`）は左の古い側の行と右の新しい側の行を同じ
  /// 数ずつ、同じ順に畳む——左右で同じ順番の項目を隠し、同じ添字の畳みに同じ高さの帯が出るので、左右の行は揃ったまま。
  static func stagedSide(
    _ lines: LineCorrespondence, old: Side, new: Side, folds: [DiffFolds.Fold] = [],
    stage: DiffStage.Context
  ) -> StagedSide {
    guard case .twoWay(let bucket, let valid) = stage.mode else {
      return stagedSide(lines, old: old, new: new, folds: folds, stage: .unavailable)
    }
    var builder = StageGutterBuilder(selection: stage.selection, hunks: lines.hunks.count)
    var left = SideWriter(limit: old.lines, hunks: lines.hunks.count)
    var right = SideWriter(limit: new.lines, hunks: lines.hunks.count)
    let styles = RowStyles.forTwoWay(bucket)
    for blocks in lines.changes {
      builder.appendSideHunk(
        StageHunkMap(bucket: bucket, valid: valid, blocks: blocks), styles: styles, left: &left,
        right: &right)
      left.spans.emit(blocks.hunk.oldLines.upperBound)
      right.spans.emit(blocks.hunk.newLines.upperBound)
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

    /// `hunks` は、積むハンクの数の見込み（ハンクごとに、操作を 2 つまで置く）。
    init(selection: DiffLineSelection?, hunks: Int) {
      self.selection = selection
      actions.reserveCapacity(hunks * 2)
    }

    // MARK: - 共通の行状態計算（3 層 `.overlap` からも利用）

    func beginHunk(_ map: StageHunkMap) -> StageHunkState {
      let block = DiffStage.Block(map.blocks, valid: map.valid)
      return StageHunkState(
        validOld: block.old, validNew: block.new, lineCount: block.lineCount,
        intersects: DiffStage.intersects(
          selection: selection, bucket: map.bucket, old: map.oldModel, new: map.newModel,
          valid: map.valid))
    }

    /// インラインの 1 行の状態。`row` は、その行で選べるもの（操作できない行なら nil）。
    mutating func inlineRowState(
      _ row: DiffLineSelection.SelectableRow?, bucket: DiffStageBucket,
      state: inout StageHunkState
    ) -> StageRow {
      let isValid = row != nil
      let selected = state.intersects && isSelected(row, bucket: bucket)
      let fill = gutterFill(isValid: isValid, isSelected: selected, bucket: bucket)
      let buttons = gutterButtons(
        isValid: isValid, isSelected: selected, bucket: bucket, state: &state)
      return StageRow(
        override: selected ? DiffStyle.selectedOverride : nil,
        gutter: GutterAttrs(
          fill: fill, buttons: buttons, selectGroup: isValid ? bucket.rawValue : nil))
    }

    /// 並列の 1 段の左右の状態。`old`・`new` は、その段の版行番号（詰め物なら nil）。塗りとボタンは左に置く。
    mutating func sideRowState(
      old: Int?, new: Int?, of map: StageHunkMap, state: inout StageHunkState
    ) -> (left: StageRow, right: StageRow) {
      let (old, new) = (map.row(old: old), map.row(new: new))
      let oldSelected = state.intersects && isSelected(old, bucket: map.bucket)
      let newSelected = state.intersects && isSelected(new, bucket: map.bucket)
      let isValid = old != nil || new != nil
      let selected = oldSelected || newSelected
      let fill = gutterFill(isValid: isValid, isSelected: selected, bucket: map.bucket)
      let buttons = gutterButtons(
        isValid: isValid, isSelected: selected, bucket: map.bucket, state: &state)
      return (
        StageRow(
          override: oldSelected ? DiffStyle.selectedOverride : nil,
          gutter: GutterAttrs(
            fill: fill, buttons: buttons, selectGroup: old == nil ? nil : map.bucket.rawValue)),
        StageRow(
          override: newSelected ? DiffStyle.selectedOverride : nil,
          gutter: GutterAttrs(selectGroup: new == nil ? nil : map.bucket.rawValue))
      )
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
