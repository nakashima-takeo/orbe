import Foundation

/// 掃除の削除の駆動。判断（何を消すか）は `WorktreeCleanModel`、実行は `WorktreeCleaner` が
/// 持ち、ここは repo の解決と「終わったら唯一の真実を引き直す」ことだけを担う。
extension WorktreePaletteDataProvider {

  /// 選択された worktree を削除する（実行と 1 件ごとの報告は `WorktreeCleaner` が担う）。
  ///
  /// 実行が終わったら git レーンを再取得し、`completion` はその列挙の着地で呼ぶ（着地の知らせの直後の組み直しが、
  /// 削除後の分類を渡す）。削除は worktree・ブランチ・汚れ・分類の複数レーンを動かすので、信頼できる唯一の情報源を
  /// 削除前のまま置かない——再取得の前に削除の終わり（`settleCleanRun`）を通すと、削除前の分類（選べる行として、
  /// 消した行も含む）が掃除へ戻る。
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
      prunablePaths: Set(facts.worktrees.filter(\.isPrunable).map(\.path)),
      occupancy: { [currentUsage] path in
        WorktreeCleanClassifier.occupancies(
          worktreePaths: [path], from: currentUsage().occupancies)[path]
      }
    ).run(requests, token: token, progress: progress) { [weak self] in
      // 削除は必ず prune の後に起きるので、分類ごと引き直してよい。作業ツリーの汚れも捨てて、引き直しの
      // 着地で全 worktree を測り直す。
      guard let self else { return completion() }
      self.discardWorktreeStatuses()
      self.facts.loadGit(repo, classifying: true, landed: completion)
    }
  }
}
