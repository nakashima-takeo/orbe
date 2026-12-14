import AppKit
import OrbeEditorCore

/// 差分の並びの変更行選択・ガター配置・進捗比更新。
extension EditorDiffList {
  /// 並列区画の境の構成（Changes は幅 52pt の操作ガター、PR 画面は 1px 罫線）。
  static func makeDivider(usesActionGutter: Bool) -> StackLayout.Divider {
    if usesActionGutter {
      return StackLayout.Divider(
        width: Theme.Layout.editorDiffActionGutter,
        color: Theme.Color.editorDiffGutterLine,
        hitWidth: Theme.Layout.editorDiffActionGutter,
        highlight: StackLayout.DividerHighlight(
          color: Theme.Color.editorDiffGutterResizeHighlight, width: Theme.Stroke.hairline),
        style: .gutter)
    }
    return StackLayout.Divider(
      width: Theme.Stroke.hairline, color: EditorStyle.hairline(Theme.Opacity.editorDiffDivider),
      hitWidth: Theme.Layout.editorDiffDividerHandle,
      highlight: StackLayout.DividerHighlight(
        color: Theme.Color.accentPrimary, width: Theme.Layout.editorResizeHighlight))
  }

  /// 変更行の番号列で選択操作があった。
  func numberSelectDidOccur(
    _ event: NumberSelectEvent, key: EditorDiff.Key, surface: any TextSurface
  ) {
    guard let diff = prepared[key], let layout = diff.numberSelectLayout(for: surface) else {
      return
    }
    let previous = lineSelection
    let next = DiffStage.applyEvent(event, to: previous, key: key, in: layout)
    guard next != previous else { return }
    let anchor: (row: NumberSelectRow, group: Int)? =
      switch event {
      case .toggle(let row, let group): (row, group)
      case .extend(let row, let group): (row, group)
      case .drag(let from, _, let group, _): (from, group)
      }
    let clickedY = anchor.flatMap { stack.viewY(of: $0.row, group: $0.group, in: surface) }
    lineSelection = next
    if let prevKey = previous?.key, prevKey != next?.key {
      prepared[prevKey]?.refreshLineSelection()
    }
    if let nextKey = next?.key {
      prepared[nextKey]?.refreshLineSelection()
    } else if let prevKey = previous?.key {
      prepared[prevKey]?.refreshLineSelection()
    }
    if previous != nil, next == nil, shape == .files {
      perform { update() }
    }
    onLineSelectionChange?(previous, next, clickedY)
  }

  /// 変更行選択を解除する。
  func clearLineSelection(redraw: Bool = true, updatesWanted: Bool = true) {
    guard let previous = lineSelection else { return }
    lineSelection = nil
    if redraw { prepared[previous.key]?.refreshLineSelection() }
    if updatesWanted, shape == .files { perform { update() } }
    onLineSelectionChange?(previous, nil, nil)
  }

  /// 選択バナーのボタンから選択行全体に対する操作を発行する。
  func performSelectedAction(_ operation: DiffStageAction.Operation) {
    guard let selection = lineSelection, !selection.isEmpty else { return }
    let action = DiffStageAction(
      bucket: selection.bucket, operation: operation, selection: selection.patchSelection,
      isSelectedLines: true, lineCount: selection.count)
    onStageAction?(selection.key, action)
  }

  /// 区画 `key` の `RowPlan` が変化した（選択行の解除と進捗リング比キャッシュの比較更新）。
  func diffPlanDidChange(_ key: EditorDiff.Key) {
    if lineSelection?.key == key {
      clearLineSelection(redraw: false)
    }
    guard let diff = prepared[key] else {
      progressCache[key] = nil
      return
    }
    let next = diff.stageProgress
    if progressCache[key] != next {
      progressCache[key] = next
      refreshHeader(key)
    }
  }
}
