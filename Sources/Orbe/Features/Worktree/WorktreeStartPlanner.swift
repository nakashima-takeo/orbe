import Foundation

enum WorktreeStartPlan: Equatable {
  case unavailable(String)
  case ready(WorktreeDestination)

  var hasWorktree: Bool {
    if case .ready(.directory) = self { return true }
    return false
  }
}

struct WorktreeStartPlanner {
  let branches: WorktreeBranchPlanner
  let isBusy: (_ worktree: String) -> Bool
  let localization: LocalizationStore

  var notFound: WorktreeStartPlan {
    .unavailable(localization.string(.conversationStartSourceNotFound))
  }

  func newBranch(at date: Date) -> WorktreeStartPlan {
    guard
      let name = WorktreeProvisionalBranchName.make(at: date, rules: branches.newBranchRules)
    else { return notFound }
    return .ready(.newBranch(name: name, base: .defaultBranch))
  }

  func localBranch(named name: String) -> WorktreeStartPlan? {
    guard let branch = branches.localBranches.first(where: { $0.name == name }) else {
      return notFound
    }
    return plan(for: branch)
  }

  func remoteBranch(named name: String) -> WorktreeStartPlan? {
    if let copy = branches.localBranches.first(where: { $0.isLocalCopy(ofRemoteBranch: name) }) {
      return plan(for: copy)
    }
    guard let branch = branches.remoteBranches.first(where: { $0.name == name }) else {
      return branches.remoteFetchLanded ? notFound : nil
    }
    return plan(for: branch)
  }

  func plan(for branch: GitBranch) -> WorktreeStartPlan? {
    plan(from: branches.plan(for: .branch(name: branch.name, pullRequest: nil, remotes: [])))
  }

  func plan(for branch: GitRemoteBranch) -> WorktreeStartPlan? {
    guard !branches.newBranchRules.localNames.contains(branch.branch) else {
      return unavailable(.cannotCreate(branch.branch))
    }
    return plan(from: .open(.remoteBranch(branch.ref, existingWorktree: nil)))
  }

  func plan(for item: GitHubOpenItem, in repo: GitHubRepoName) -> WorktreeStartPlan? {
    guard let subject = WorktreeBranchSubject(item, in: repo) else { return notFound }
    return plan(from: branches.plan(for: subject))
  }

  private func plan(from plan: WorktreeBranchPlan) -> WorktreeStartPlan? {
    switch plan {
    case .pending: return nil
    case .unavailable(let reason): return unavailable(reason)
    case .create(let name): return .ready(.newBranch(name: name, base: .defaultBranch))
    case .open(let destination):
      switch destination {
      case .directory(let path): return existingWorktree(at: path)
      case .localBranch(let name), .newBranch(let name, _):
        return newWorktree(destination, for: name)
      case .remoteBranch(let ref, _): return newWorktree(destination, for: ref.branch)
      }
    }
  }

  private func existingWorktree(at path: String) -> WorktreeStartPlan {
    let reason: L10nKey
    if isBusy(path) {
      reason = .conversationStartWorktreeBusy
    } else if branches.worktrees.contains(where: { $0.path == path && $0.isBeingCreated }) {
      reason = .conversationStartWorktreeIncomplete
    } else {
      return .ready(.directory(path: path))
    }
    return .unavailable(
      localization.format(reason, (path as NSString).abbreviatingWithTildeInPath))
  }

  private func newWorktree(
    _ destination: WorktreeDestination, for branch: String
  ) -> WorktreeStartPlan {
    if let lost = branches.worktrees.first(where: { $0.isPrunable && $0.branch == branch }) {
      return unavailable(.worktreePathOccupied(path: lost.path, branch: branch))
    }
    return branches.newBranchRules.occupiedDestination(for: branch).map(unavailable)
      ?? .ready(destination)
  }

  private func unavailable(_ reason: WorktreeBranchUnavailable) -> WorktreeStartPlan {
    .unavailable(reason.text(localization, short: false))
  }
}

extension GitBranch {
  fileprivate func isLocalCopy(ofRemoteBranch remoteName: String) -> Bool {
    guard let upstream, upstream.ref == "refs/remotes/\(remoteName)" else { return false }
    return GitRemoteBranchRef(remote: upstream.remote, branch: name).name == remoteName
  }
}
