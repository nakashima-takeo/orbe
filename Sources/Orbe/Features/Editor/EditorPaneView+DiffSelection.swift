import AppKit
import OrbeEditorCore

extension EditorPaneView {
  enum SelectionScrollTransition {
    case appear(clickedY: CGFloat?)
    case disappear
    case reset
  }

  func selectionBannerRoot() -> DiffSelectionBanner {
    DiffSelectionBanner(
      state: selectionBanner, localization: localization, fontResolver: fontResolver,
      onAction: { [weak self] operation in
        self?.diffList?.stack.userDidInput()
        self?.diffList?.performSelectedAction(operation)
      },
      onClear: { [weak self] in
        self?.diffList?.stack.userDidInput()
        self?.diffList?.clearLineSelection()
      })
  }

  func stageActionDidOccur(
    _ key: EditorDiff.Key, _ action: DiffStageAction, in list: EditorDiffList
  ) {
    preparedStageAction(key, action, in: list)()
  }

  func preparedStageAction(
    _ key: EditorDiff.Key, _ action: DiffStageAction, in list: EditorDiffList
  ) -> () -> Void {
    let scm = self.scm
    let kind = action.operation.scmKind
    switch list.diff(of: key)?.preparePartial(action) ?? .notReady {
    case .notReady:
      return { scm.control.reportFailure(kind, cause: .git(.contentMismatch)) }
    case .rejected(let cause):
      return { scm.control.reportFailure(kind, cause: cause) }
    case .ready(.stage(let request)):
      return { scm.stagePartial(request) }
    case .ready(.unstage(let request)):
      return { scm.unstagePartial(request) }
    case .ready(.discard(let request, let trashesFile)):
      let content = ScmDiscardGate.partialConfirmation(
        path: key.path, lineCount: action.lineCount, trashesFile: trashesFile,
        language: localization.language)
      return { [weak self] in
        self?.confirm.show(content) { scm.discardPartial(request, trashesFile: trashesFile) }
      }
    }
  }

  func syncSelectionBanner(for list: EditorDiffList) {
    guard let selection = list.lineSelection else { return }
    selectionBanner.bucket = selection.bucket
    selectionBanner.count = selection.count
  }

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
      list.compensateSelectionScroll(by: amount)
    case .disappear:
      list.revertSelectionScroll()
    case .reset:
      list.forgetSelectionScroll()
    case nil:
      break
    }
  }
}
