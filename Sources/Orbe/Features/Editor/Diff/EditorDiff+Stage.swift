import Foundation
import OrbeEditorCore

extension EditorDiff {
  var usesStageGutter: Bool { id.kind.usesStageGutter }

  var stageProgress: DiffStageProgress? {
    guard content == .ready, let plan = applied?.plan, case .layered(let layers, _) = plan,
      case .layered(let stagedValid, let unstagedValid)? = stageMode(for: plan)
    else { return nil }
    return DiffStage.stageProgress(
      segments: layers.segments, stagedValid: stagedValid, unstagedValid: unstagedValid)
  }

  func stageMode(for plan: RowPlan) -> DiffStage.Mode? {
    guard usesStageGutter, !isSubmodule else { return nil }
    let oldRope = oldSide.isAbsent ? nil : old?.text
    let newRope = currentNewRope
    switch plan {
    case .twoWay:
      let bucket: DiffStageBucket = id.kind == .staged ? .staged : .unstaged
      return .twoWay(bucket: bucket, valid: DiffStage.ValidLines(old: oldRope, new: newRope))
    case .layered:
      let stagedValid = DiffStage.ValidLines(
        old: DiffStage.SideText(oldRope), new: layeredIndexSide)
      let unstagedValid = DiffStage.ValidLines(
        old: layeredIndexSide, new: DiffStage.SideText(newRope))
      return .layered(stagedValid: stagedValid, unstagedValid: unstagedValid)
    }
  }

  func stageContext(mode: DiffStage.Mode?, clearingSelection: Bool = false) -> DiffStage.Context? {
    guard let mode else { return nil }
    if clearingSelection { return DiffStage.Context(mode: mode, selection: nil) }
    let current = currentLineSelection()
    let own = current?.key == id ? current : nil
    return DiffStage.Context(mode: mode, selection: own)
  }

  func numberSelectLayout(for surface: any TextSurface) -> DiffStage.Layout? {
    guard content == .ready, let applied, let mode = stageMode(for: applied.plan) else {
      return nil
    }
    return DiffStage.Layout(
      plan: applied.plan, mode: mode, isSide: applied.mode == .side, isLeft: surface === oldSurface)
  }

  func refreshLineSelection() {
    guard presented != nil, content == .ready else { return }
    applyRows()
  }

  var currentNewRope: TextRope? {
    if let document { return document.text }
    return newRevisionSide.isAbsent ? nil : newRevision?.text
  }
}

extension EditorDiff: SurfaceActionGutterTarget {
  func surface(_ surface: any TextSurface, didPressGutterButton id: Int) {
    guard gutterActions.indices.contains(id) else { return }
    onStageAction?(gutterActions[id])
  }
}

extension EditorDiff: SurfaceNumberSelectTarget {
  func surface(_ surface: any TextSurface, isNumberRowSelected row: NumberSelectRow, group: Int)
    -> Bool
  {
    guard let selection = currentLineSelection(), selection.key == id,
      let layout = numberSelectLayout(for: surface),
      let mapped = DiffStage.mapRow(row, group: group, in: layout),
      mapped.bucket == selection.bucket
    else { return false }
    return selection.contains(mapped.target)
  }

  func surface(_ surface: any TextSurface, didSelectNumbers event: NumberSelectEvent) {
    onNumberSelect?(event, surface)
  }
}
