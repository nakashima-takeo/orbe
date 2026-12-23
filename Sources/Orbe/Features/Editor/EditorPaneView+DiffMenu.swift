import AppKit
import OrbeEditorCore

/// 差分の本文と、差分のファイルの見出しの右クリックのメニュー（PR の画面の差分は持たない）。
extension EditorPaneView {
  // MARK: - 本文

  /// 差分の面 `surface` の本文のメニュー（PR の画面の差分なら nil）。
  func diffBodyMenu(_ pressed: SurfaceMenuTarget.Body, on surface: any TextSurface) -> NSMenu? {
    guard let list = diffList, let diff = list.diff(on: surface) else { return nil }
    if diff.id.kind.screen == .pullRequest { return nil }
    let key = diff.id
    let target = diff.menuTarget(pressed, on: surface)
    let edits = diffEditItems(pressed, target, isEditable: surface.isEditable)
    guard let target else { return ActionMenu.make([edits]) }
    let reference = FileReference(
      url: key.url, lines: target.lines.map { $0.lowerBound + 1...$0.upperBound + 1 })
    let copyReference =
      reference.lines == nil ? [] : [copyReferenceItem(reference, path: key.path)]
    var stage: [ActionMenu.Item] = []
    var discard: [ActionMenu.Item] = []
    switch target.change?.bucket {
    case .unstaged?:
      stage = partialItems(.stage, of: target, key, in: list)
      discard = partialItems(.discard, of: target, key, in: list)
    case .staged?: stage = partialItems(.unstage, of: target, key, in: list)
    case nil: break
    }
    return ActionMenu.make([
      edits + copyReference,
      stage + openFileItems(key.url, line: target.pressedLine.map { $0 + 1 })
        + enterExistingReferenceItems(reference),
      discard,
    ])
  }

  /// カットとペーストは、編集できる面で、差し込んだ行の上でないときに出す。
  private func diffEditItems(
    _ pressed: SurfaceMenuTarget.Body, _ target: DiffMenuTarget?, isEditable: Bool
  ) -> [ActionMenu.Item] {
    let selects = target.map { $0.text == nil } ?? (pressed.selection.length > 0)
    let copy =
      if let text = target?.text {
        item(.menuCopy, isEnabled: !text.isEmpty) { _ in AppPasteboard.copy(text) }
      } else {
        item(.menuCopy, isEnabled: selects) { $0.sendToFocus(#selector(NSText.copy(_:))) }
      }
    if case .inserted? = pressed.pressedRow { return [copy] }
    guard isEditable else { return [copy] }
    return [
      item(.menuCut, isEnabled: selects) { $0.sendToFocus(#selector(NSText.cut(_:))) }, copy,
      item(.menuPaste, isEnabled: pressed.canPaste) {
        $0.sendToFocus(#selector(NSText.paste(_:)))
      },
    ]
  }

  /// 部分操作の項目。対象と期待値は、項目を組む時点で決める。
  private func partialItems(
    _ operation: DiffStageAction.Operation, of target: DiffMenuTarget, _ key: EditorDiff.Key,
    in list: EditorDiffList
  ) -> [ActionMenu.Item] {
    guard let action = target.change?.action(operation) else { return [] }
    let perform = preparedStageAction(key, action, in: list)
    return [scmItem(titled: partialTitle(action)) { _ in perform() }]
  }

  private func partialTitle(_ action: DiffStageAction) -> String {
    let language = localization.language
    guard action.isSelectedLines else {
      return L10n.string(action.operation.scmKind.title, language)
    }
    let count = action.lineCount
    let key: L10nKey =
      switch (action.operation, count == 1) {
      case (.stage, true): .editorDiffStageSelectedOne
      case (.stage, false): .editorDiffStageSelectedOther
      case (.unstage, true): .editorDiffUnstageSelectedOne
      case (.unstage, false): .editorDiffUnstageSelectedOther
      case (.discard, true): .editorDiffDiscardSelectedOne
      case (.discard, false): .editorDiffDiscardSelectedOther
      }
    return L10n.format(key, language, count)
  }

  // MARK: - 見出し

  /// 差分のファイル `key` の見出しのメニュー（PR の画面の差分なら nil）。「ファイルを開く」は、見出しのボタンと同じ経路で開く。
  func diffHeaderMenu(_ key: EditorDiff.Key, in list: EditorDiffList) -> NSMenu? {
    if key.kind.screen == .pullRequest { return nil }
    let path = key.path
    var stage: [ActionMenu.Item] = []
    var discard: [ActionMenu.Item] = []
    switch stageState(for: key, diff: nil) {
    case .staged?: stage = unstageFileItems(path)
    case .unstaged?:
      stage = stageFileItems(path)
      discard = discardFileItems(path)
    case .partial?:
      stage = stageFileItems(path) + unstageFileItems(path)
      discard = discardFileItems(path)
    case nil: break
    }
    let open = openFileItems(key.url) { [weak list] pane in
      guard let list, pane.diffList === list else { return NSSound.beep() }
      list.headerDidPress(key, .openFile)
    }
    return ActionMenu.make([
      stage + open + enterExistingReferenceItems(FileReference(url: key.url))
        + revealItems(key.url),
      copyPathItems(key.url, relative: path), discard,
    ])
  }
}
