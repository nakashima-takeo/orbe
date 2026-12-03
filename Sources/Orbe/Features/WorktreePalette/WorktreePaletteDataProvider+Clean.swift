import Foundation

/// clean の削除の駆動。判断（何を消すか）は `WorktreeCleanModel`、実行は `WorktreeCleaner` が
/// 持ち、ここは repo の解決と「終わったら唯一の真実を引き直す」ことだけを担う。
extension WorktreePaletteDataProvider {

  /// 選択された worktree を削除する（実行と 1 件ごとの報告は `WorktreeCleaner` が担う）。
  ///
  /// 完了と同時に git レーンを引き直す。削除は worktree・ブランチ・汚れ・分類の複数レーンを動かすので、
  /// 唯一の真実を削除前のまま置かない——引き直しが着地すると、一覧の Worktrees セクションと
  /// `候補 N 件` バッジから消えた worktree が落ちる。
  func deleteWorktrees(
    _ requests: [CleanDeleteRequest], token: CleanRunToken,
    progress: @escaping (CleanProgress) -> Void, completion: @escaping () -> Void
  ) {
    guard let repo = facts.repo else {
      for request in requests {
        progress(
          .finished(
            path: request.path,
            outcome: .failed(
              CleanFailure(
                step: .worktree, log: localization.string(.worktreePaletteErrNotGitRepo)))))
      }
      completion()
      return
    }
    WorktreeCleaner(
      repo: repo, localization: localization,
      prunablePaths: Set(facts.worktrees.filter(\.isPrunable).map(\.path))
    ).run(requests, token: token, progress: progress) { [weak self] in
      // 削除は必ず prune の後に起きるので、分類ごと引き直してよい。作業ツリーの汚れも捨てて、引き直しの
      // 着地で全 worktree を測り直す。
      self?.discardWorktreeStatuses()
      self?.facts.loadGit(repo, classifying: true)
      completion()
    }
  }
}
