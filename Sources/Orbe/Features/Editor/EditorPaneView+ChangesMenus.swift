import AppKit

/// Changes のファイルをステージ・解除・破棄する項目。対象は区分とパスで持ち、選んだ時点の一覧から引き直す。無くなっているか、
/// その操作ができなくなっていれば拒否する。
extension EditorPaneView {
  /// 変更をステージ（「変更」のファイル `path` をステージできるとき）。競合の有無が右クリックした時点と違えば、競合の印が
  /// 残ったまま解決済みにしうるので拒否する。
  func stageFileItems(_ path: String) -> [ActionMenu.Item] {
    guard let file = scm.changes.file(in: .changes, path: path), file.canStage else { return [] }
    let applies: (ScmChanges.File) -> Bool = {
      $0.canStage && $0.isConflicted == file.isConflicted
    }
    return [fileItem(.stage, path, in: .changes, where: applies) { $0.scm.stage([$1.row]) }]
  }

  /// ステージを解除（`path` が「ステージ済み」に在るとき）。
  func unstageFileItems(_ path: String) -> [ActionMenu.Item] {
    guard scm.changes.file(in: .staged, path: path) != nil else { return [] }
    return [fileItem(.unstage, path, in: .staged) { $0.scm.unstage([$1.row]) }]
  }

  /// 変更を破棄（「変更」のファイル `path` を破棄できるとき）。変わり方が右クリックした時点と違えば、戻し方も違いうるので
  /// 拒否する。
  func discardFileItems(_ path: String) -> [ActionMenu.Item] {
    guard let file = scm.changes.file(in: .changes, path: path), file.canDiscard else { return [] }
    let isUnchanged: (ScmChanges.File) -> Bool = { $0 == file }
    return [fileItem(.discard, path, in: .changes, where: isUnchanged) { $0.confirmDiscard([$1]) }]
  }

  private func fileItem(
    _ operation: DiffStageAction.Operation, _ path: String, in section: ScmSection,
    where applies: @escaping (ScmChanges.File) -> Bool = { _ in true },
    _ action: @escaping (EditorPaneView, ScmChanges.File) -> Void
  ) -> ActionMenu.Item {
    scmItem(titled: L10n.string(operation.scmKind.title, localization.language)) { pane in
      guard let file = pane.scm.changes.file(in: section, path: path), applies(file) else {
        return NSSound.beep()
      }
      action(pane, file)
    }
  }
}
