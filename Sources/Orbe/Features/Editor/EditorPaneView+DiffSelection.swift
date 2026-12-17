import AppKit
import OrbeEditorCore

/// 差分の変更行選択バナー・スクロール補正・操作ガターからの部分操作の結線。
extension EditorPaneView {
  /// 選択バナー出現・消失に伴う 1 回の縦スクロール補正指示。
  enum SelectionScrollTransition {
    case appear(clickedY: CGFloat?)
    case disappear
    case reset
  }

  /// 行選択バナーの SwiftUI ルート。
  func selectionBannerRoot() -> DiffSelectionBanner {
    DiffSelectionBanner(
      state: selectionBanner, localization: localization, fontResolver: fontResolver,
      onAction: { [weak self] operation in self?.diffList?.performSelectedAction(operation) },
      onClear: { [weak self] in self?.diffList?.clearLineSelection() })
  }

  /// 操作ガターまたは選択バナーからの部分操作——期待値構築とガードを行い、破棄は常に面内確認を挟んで実行する。
  func stageActionDidOccur(
    _ key: EditorDiff.Key, _ action: DiffStageAction, in list: EditorDiffList
  ) {
    let kind = action.operation.scmKind
    guard let diff = list.diff(of: key) else {
      scm.control.reportFailure(kind, cause: .git(.contentMismatch))
      return
    }
    switch diff.preparePartial(action) {
    case .notReady:
      scm.control.reportFailure(kind, cause: .git(.contentMismatch))
    case .rejected(let cause):
      scm.control.reportFailure(kind, cause: cause)
    case .ready(.stage(let request)):
      scm.stagePartial(request)
    case .ready(.unstage(let request)):
      scm.unstagePartial(request)
    case .ready(.discard(let request, let trashesFile)):
      let content = ScmDiscardGate.partialConfirmation(
        path: key.path, lineCount: action.lineCount, trashesFile: trashesFile,
        language: localization.language)
      confirm.show(content) { [weak self] in
        self?.scm.discardPartial(request, trashesFile: trashesFile)
      }
    }
  }

  func syncSelectionBanner(for list: EditorDiffList) {
    guard let selection = list.lineSelection else { return }
    selectionBanner.bucket = selection.bucket
    selectionBanner.count = selection.count
  }

  /// 同一 `EditorDiffList` での行選択変化——バナー内容を更新し、空⇄非空遷移時だけスクロール補正を同期反映する。
  /// `EditorDocument.receive()` 内の `onPlanChange` からも呼ばれるため、pane 全体の `layoutSubtreeIfNeeded()`
  /// （末尾で `prepareBodyIfVisible()` を呼ぶ）は通さず、バナー・面の並びの枠と補正・`dock` の帯高さだけを確定させる。
  func diffLineSelectionDidChange(
    in list: EditorDiffList, change: EditorDiffList.LineSelectionChange
  ) {
    syncSelectionBanner(for: list)
    let transition: SelectionScrollTransition
    switch change {
    case .appeared(let clickedY):
      transition = .appear(clickedY: clickedY)
    case .cleared(let compensateScroll):
      transition = compensateScroll ? .disappear : .reset
    case .updated:
      return
    }
    transactSurfaces { layoutDiff(list, selectionScroll: transition) }
    layoutDock()
  }

  /// バナー出現・消失スクロール補正を `stack.view.frame` 更新直後の同一取引内で適用する。
  func applySelectionScroll(
    _ transition: SelectionScrollTransition?, for list: EditorDiffList, previousScrollY: CGFloat
  ) {
    switch transition {
    case .appear(let clickedY):
      let amount: CGFloat
      if previousScrollY > 0 {
        let header = list.hasStickyHeaderAtTop ? Theme.Layout.editorDiffHeader : 0
        amount =
          clickedY.map { min(Theme.Layout.editorDiffSelectionBanner, max(0, $0 - header)) }
          ?? Theme.Layout.editorDiffSelectionBanner
      } else {
        amount = 0
      }
      selectionScrollAmount = amount
      if amount > 0 { list.stack.adjustScroll(by: amount) }
    case .disappear:
      let remembered = selectionScrollAmount
      selectionScrollAmount = nil
      if let remembered, remembered > 0 {
        list.stack.adjustScroll(by: -remembered)
      }
    case .reset:
      selectionScrollAmount = nil
    case nil:
      break
    }
  }
}
