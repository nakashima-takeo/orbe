import Foundation
import OrbeEditorCore

/// 差分のステージ操作（ガター構成・進捗比算出・行番号選択ターゲット・ガター押下ターゲット）。
extension EditorDiff {
  /// Changes 画面の操作ガターを使う差分か（PR 画面は false）。
  var usesStageGutter: Bool { !id.kind.isPullRequest }

  /// 3 層差分の有効ハンク進捗比（`.layered` かつ `!source.isSubmodule` かつ `staged > 0 && unstaged > 0` のときだけ返す）。
  var stageProgress: DiffStageProgress? {
    guard content == .ready, case .layered(let segments, let newSide)? = appliedPlan,
      case .layered(let stagedValid, let unstagedValid)? = stageMode(
        for: .layered(segments: segments, newSide: newSide))
    else { return nil }
    return DiffStage.stageProgress(
      segments: segments, stagedValid: stagedValid, unstagedValid: unstagedValid)
  }

  /// 現在の解決状態と並び計画からステージ構成（区分と片側不在末尾センチネル除外範囲）を導く。
  /// PR やサブモジュール由来（`Subproject commit`）では nil を返し、ガターボタン・行番号選択を抑止する。
  func stageMode(for plan: RowPlan) -> DiffStage.Mode? {
    guard usesStageGutter, !source.isSubmodule else { return nil }
    let oldRope = oldSide.isAbsent ? nil : old?.text
    let newRope = currentNewRope
    switch plan {
    case .twoWay:
      let bucket: DiffStageBucket = id.kind == .staged ? .staged : .unstaged
      return .twoWay(bucket: bucket, valid: DiffStage.ValidLines(old: oldRope, new: newRope))
    case .layered:
      let indexText = resolved.layeredIndex
      let stagedValid = Self.validLines(oldRope: oldRope, newText: indexText)
      let unstagedValid = Self.validLines(oldText: indexText, newRope: newRope)
      return .layered(stagedValid: stagedValid, unstagedValid: unstagedValid)
    }
  }

  /// 並び構築へ渡すステージ文脈（このファイル自身の選択状態だけを渡す。並び計画が変わった直後は選択が解除されるため空で組む）。
  func stageContext(for plan: RowPlan, clearingSelection: Bool = false) -> DiffStage.Context? {
    guard let mode = stageMode(for: plan) else { return nil }
    if clearingSelection { return DiffStage.Context(mode: mode, selection: nil) }
    let current = currentLineSelection()
    let own = current?.key == id ? current : nil
    return DiffStage.Context(mode: mode, selection: own)
  }

  /// 面 `surface` の行番号選択イベントを座標変換するためのレイアウト。
  func numberSelectLayout(for surface: any TextSurface) -> DiffStage.Layout? {
    guard content == .ready, let plan = appliedPlan, let mode = stageMode(for: plan),
      let presented
    else { return nil }
    return DiffStage.Layout(
      plan: plan, mode: mode, isSide: presented == .side, isLeft: surface === oldSurface)
  }

  /// 変更行選択の変化をガターと行強調へ反映する。
  func refreshLineSelection() {
    guard presented != nil, content == .ready else { return }
    applyRows()
  }

  private var currentNewRope: TextRope? {
    if let document { return document.text }
    return newRevisionSide.isAbsent ? nil : newRevision?.text
  }

  private static func validLines(oldRope: TextRope?, newText: String?) -> DiffStage.ValidLines {
    switch (oldRope, newText) {
    case (let old?, nil): DiffStage.ValidLines(oldLimit: DiffStage.ValidLines.limit(of: old))
    case (nil, let new?): DiffStage.ValidLines(newLimit: DiffStage.ValidLines.limit(of: new))
    default: .unrestricted
    }
  }

  private static func validLines(oldText: String?, newRope: TextRope?) -> DiffStage.ValidLines {
    switch (oldText, newRope) {
    case (let old?, nil): DiffStage.ValidLines(oldLimit: DiffStage.ValidLines.limit(of: old))
    case (nil, let new?): DiffStage.ValidLines(newLimit: DiffStage.ValidLines.limit(of: new))
    default: .unrestricted
    }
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
