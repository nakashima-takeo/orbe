import AppKit
import OrbeEditorCore

/// 差分の並びの変更行選択・ガター配置・進捗比更新。
extension EditorDiffList {
  /// 変更行選択の変化種別（バナーとスクロール補正の扱いを含む）。
  enum LineSelectionChange {
    case appeared(clickedY: CGFloat?)
    case updated
    case cleared(compensateScroll: Bool)
  }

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

  /// 面 `surface` を見せている、用意している区画の差分 1 つ。
  func diff(on surface: any TextSurface) -> EditorDiff? {
    prepared.values.first { $0.newSurface === surface || $0.oldSurface === surface }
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
      if shape == .files { perform { update() } }
      prepared[prevKey]?.refreshLineSelection()
    }
    if let nextKey = next?.key {
      prepared[nextKey]?.refreshLineSelection()
    }
    guard lineSelection == next else { return }
    let change: LineSelectionChange =
      if previous == nil, next != nil {
        .appeared(clickedY: clickedY)
      } else if previous != nil, next == nil {
        .cleared(compensateScroll: true)
      } else {
        .updated
      }
    onLineSelectionChange?(change)
  }

  /// 変更行選択のバナーが出た——見えている行を保つため、並びを `amount`（pt）だけ下へ送り、その量を覚える。
  func compensateSelectionScroll(by amount: CGFloat) {
    selectionScroll = amount
    if amount > 0 { stack.adjustScroll(by: amount) }
  }

  /// 変更行選択のバナーが消える——覚えている補正を位置から戻して忘れる（補正していなければ何もしない）。
  func revertSelectionScroll() {
    guard let amount = selectionScroll else { return }
    selectionScroll = nil
    if amount > 0 { stack.adjustScroll(by: -amount) }
  }

  /// 覚えている補正を、位置から戻さずに忘れる（区画の差分 1 つを作り直し、位置そのものを置き直す）。
  func forgetSelectionScroll() {
    selectionScroll = nil
  }

  /// 変更行選択を解除する。
  func clearLineSelection(redraw: Bool = true) {
    guard let previous = lineSelection else { return }
    lineSelection = nil
    if redraw { prepared[previous.key]?.refreshLineSelection() }
    if shape == .files { perform { update() } }
    onLineSelectionChange?(.cleared(compensateScroll: true))
  }

  /// 変更行選択と起点を、載っている並びの対の両側へ広げる（選んだ行の数は変わらない）。
  func joinSelectedPairs() {
    guard let selection = lineSelection, let plan = prepared[selection.key]?.applied?.plan else {
      return
    }
    lineSelection = selection.joiningPairs(in: plan.lines(for: selection.bucket))
  }

  /// 選択バナーのボタンから選択行全体に対する操作を発行する。
  func performSelectedAction(_ operation: DiffStageAction.Operation) {
    guard let selection = lineSelection, !selection.isEmpty else { return }
    let action = DiffStageAction(
      bucket: selection.bucket, operation: operation, selection: selection)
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
