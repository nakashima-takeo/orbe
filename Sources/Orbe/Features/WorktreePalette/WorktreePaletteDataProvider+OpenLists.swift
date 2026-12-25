import Foundation

extension WorktreePaletteDataProvider {
  func openOpenLists() {
    guard openListsRoot == nil, facts.hasLandedGit else { return }
    let root = facts.worktreeBase
    openListsRoot = root
    openLists.open(root: root)
    observeOpenLists()
  }

  private func observeOpenLists() {
    guard let root = openListsRoot else { return }
    withObservationTracking {
      _ = viewer.login
      if let repo = openLists.roots[root]?.repo { _ = openLists.repositories[repo] }
    } onChange: { [weak self] in
      DispatchQueue.main.async {
        guard let self, self.model != nil else { return }
        self.rebuild()
        self.observeOpenLists()
      }
    }
  }

  func gitHubSnapshot(
    planner: WorktreeBranchPlanner,
    worktreePullRequests: [WorktreeBranchKey: WorktreeBranchPRSummary]
  ) -> WorktreePaletteGitHub {
    var snapshot = WorktreePaletteGitHub()
    snapshot.login = viewer.login
    snapshot.branchPullRequests = worktreePullRequests
    guard let root = openListsRoot, let entry = openLists.roots[root] else { return snapshot }
    snapshot.resolution = entry.resolution
    snapshot.repo = entry.repo
    guard let repo = entry.repo, let lists = openLists.repositories[repo] else { return snapshot }
    snapshot.issues = Self.byRecentUpdate(lists.issues)
    snapshot.pullRequests = Self.byRecentUpdate(lists.pullRequests)
    snapshot.reviewRequests = lists.reviewRequests
    let pullRequests = snapshot.pullRequests.items ?? []
    snapshot.pullRequestPlans = WorktreePaletteGitHub.pullRequestPlans(
      pullRequests, in: repo, planner: planner)
    let open = openBranchPullRequests(pullRequests, planner: planner)
    snapshot.branchPullRequests.merge(open) { worktree, _ in worktree }
    return snapshot
  }

  private static func byRecentUpdate(_ list: GitHubOpenLists.List) -> GitHubOpenLists.List {
    var sorted = list
    sorted.items = list.items.map(GitHubOpenItem.byRecentUpdate)
    return sorted
  }

  private func openBranchPullRequests(
    _ pullRequests: [GitHubOpenItem], planner: WorktreeBranchPlanner
  ) -> [WorktreeBranchKey: WorktreeBranchPRSummary] {
    guard case .settled(let resolved) = planner.remoteLedger else { return [:] }
    var byHead: [GitHubBranchRef: Int] = [:]
    for item in pullRequests {
      guard let head = item.pullRequest?.head else { continue }
      if byHead[head] == nil { byHead[head] = item.number }
    }
    guard !byHead.isEmpty else { return [:] }
    let identities = GitHubBranchIdentities(
      resolved: resolved, localBranches: planner.localBranches)
    let worktreeBranches = Set(Self.worktreeBranches(of: planner.worktrees))
    var out: [WorktreeBranchKey: WorktreeBranchPRSummary] = [:]
    func add(_ key: WorktreeBranchKey, _ identity: GitHubBranchIdentity) {
      guard case .ref(let ref) = identity, let number = byHead[ref] else { return }
      out[key] = WorktreeBranchPRSummary(number: number, state: .open)
    }
    for branch in planner.localBranches where !worktreeBranches.contains(branch.name) {
      add(.local(branch.name), identities.local(branch.name))
    }
    for branch in planner.remoteBranches {
      add(.remote(branch.name), identities.remote(branch.name))
    }
    return out
  }
}
