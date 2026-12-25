import Foundation

extension WorktreePaletteDataProvider {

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
      guard let self else { return completion() }
      self.discardWorktreeStatuses()
      self.facts.loadGit(repo, classifying: true, landed: completion)
    }
  }
}
