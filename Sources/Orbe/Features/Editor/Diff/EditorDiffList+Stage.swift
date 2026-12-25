import AppKit
import OrbeEditorCore

extension EditorDiffList {
  enum LineSelectionChange {
    case appeared(clickedY: CGFloat?)
    case updated
    case cleared(compensateScroll: Bool)
  }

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

  func diff(on surface: any TextSurface) -> EditorDiff? {
    prepared.values.first { $0.newSurface === surface || $0.oldSurface === surface }
  }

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

  func compensateSelectionScroll(by amount: CGFloat) {
    selectionScroll = amount
    if amount > 0 { stack.adjustScroll(by: amount) }
  }

  func revertSelectionScroll() {
    guard let amount = selectionScroll else { return }
    selectionScroll = nil
    if amount > 0 { stack.adjustScroll(by: -amount) }
  }

  func forgetSelectionScroll() {
    selectionScroll = nil
  }

  func clearLineSelection(redraw: Bool = true) {
    guard let previous = lineSelection else { return }
    lineSelection = nil
    if redraw { prepared[previous.key]?.refreshLineSelection() }
    if shape == .files { perform { update() } }
    onLineSelectionChange?(.cleared(compensateScroll: true))
  }

  func joinSelectedPairs() {
    guard let selection = lineSelection, let plan = prepared[selection.key]?.applied?.plan else {
      return
    }
    lineSelection = selection.joiningPairs(in: plan.lines(for: selection.bucket))
  }

  func performSelectedAction(_ operation: DiffStageAction.Operation) {
    guard let selection = lineSelection, !selection.isEmpty else { return }
    let action = DiffStageAction(
      bucket: selection.bucket, operation: operation, selection: selection)
    onStageAction?(selection.key, action)
  }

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
