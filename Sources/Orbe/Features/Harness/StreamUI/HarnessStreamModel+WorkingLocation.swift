import Foundation

/// 作業場所と、ログと回答の本文が指すファイルの実在確認の基準。
extension HarnessStreamModel {
  /// 作業場所とファイルの実在確認の基準を読み直す。初期表示・会話の差し替え・ターン完了・タブ選択・前面復帰で呼び、
  /// 高頻度の使用量通知やストリーミングでは呼ばない（`git checkout` やファイルの増減への追従はこの契機の粒度で足りる）。
  func refreshWorkingLocation() {
    let cwd = resolvedCwdPath()
    fileReferenceStore.invalidate()
    // 消えたフォルダから worktree の根を求めると、祖先にある別の checkout になる。
    let hasFolder = FileManager.default.fileExists(atPath: cwd)
    fileReferenceScope = HarnessFileReferenceScope(
      cwd: cwd, worktreeRoot: hasFolder ? GitWorktreeRoot.root(of: cwd) : "",
      revision: fileReferenceScope.revision &+ 1)
    let next =
      if let preview = previewSource {
        preview.workingLocation
      } else {
        HarnessWorkingLocation.resolve(cwd: cwd)
      }
    guard next != workingLocation else { return }
    workingLocation = next
  }
}
