import Foundation

enum WorktreeStatusState: Equatable {
  case fetching
  case loaded(GitWorktreeStatusCounts)
  case unverified
}

extension WorktreePaletteDataProvider {

  func loadWorktreeStatuses(_ repo: GitRepo) {
    let present = Set(facts.worktrees.map(\.path))
    worktreeStatuses = worktreeStatuses.filter { present.contains($0.key) }
    let generation = statusGeneration
    for worktree in facts.worktrees
    where !worktree.isPrunable && worktreeStatuses[worktree.path] == nil {
      let path = worktree.path
      worktreeStatuses[path] = .fetching
      repo.worktreeStatusCounts(at: path) { [weak self] counts in
        guard let self, generation == self.statusGeneration,
          self.worktreeStatuses[path] == .fetching
        else { return }
        self.worktreeStatuses[path] = counts.map(WorktreeStatusState.loaded) ?? .unverified
        self.rebuild()
      }
    }
  }

  func discardWorktreeStatuses() {
    worktreeStatuses = [:]
    statusGeneration += 1
  }

  var landedWorktreeStatuses: [String: GitWorktreeStatusCounts] {
    worktreeStatuses.compactMapValues { state in
      guard case .loaded(let counts) = state else { return nil }
      return counts
    }
  }

  var cleanStatusPendingPaths: Set<String> {
    let occupied = WorktreeCleanClassifier.occupancies(
      worktreePaths: facts.worktrees.map(\.path), from: usage.occupancies)
    return Set(
      facts.worktrees.filter { worktree in
        guard !worktree.isMain, !worktree.isPrunable, occupied[worktree.path] == nil else {
          return false
        }
        switch worktreeStatuses[worktree.path] {
        case .loaded, .unverified: return false
        case .fetching, nil: return true
        }
      }.map(\.path))
  }
}
