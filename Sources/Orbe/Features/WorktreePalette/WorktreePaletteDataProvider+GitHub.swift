import Foundation

extension WorktreePaletteDataProvider {
  func applyResolvedRepository() {
    if let repo = facts.repo {
      loadBranchPullRequests(repo)
      startCleanProbe(repo, .changedTargets)
    }
    rebuild()
  }

  func loadBranchPullRequests(_ repo: GitRepo) {
    guard facts.githubReady, case .settled(let resolved) = facts.remoteLedger else { return }
    let identities = GitHubBranchIdentities(resolved: resolved, localBranches: facts.localBranches)
    let heads = Self.worktreeBranches(of: facts.worktrees).filter { branch in
      if case .ref = identities.local(branch) { return true }
      return false
    }
    let seen = Set(heads)
    branchPRFetches = branchPRFetches.filter { seen.contains($0.key) }
    let pending = heads.filter { branchPRFetches[$0] == nil }
    guard !pending.isEmpty else { return }
    for head in pending { branchPRFetches[head] = .fetching }
    gitHub.branchPullRequests(cwd: repo.root, heads: pending) { [weak self] head, fetched in
      let prs = try? fetched.get()
      if let prs {
        GitHubCache.shared.setBranchPullRequests(prs, head: head, for: repo.commonDir)
      }
      self?.applyFetchedBranchPRs(head: head, prs)
    }
  }

  var branchPRStates: [String: BranchPRState] {
    let branches = Self.worktreeBranches(of: facts.worktrees)
    func all(_ state: BranchPRState) -> [String: BranchPRState] {
      Dictionary(uniqueKeysWithValues: branches.map { ($0, state) })
    }
    guard let probed = facts.probedGitHubState else { return all(.fetching) }
    guard probed == .ready else { return all(.loaded([])) }
    guard case .settled(let resolved) = facts.remoteLedger else { return all(.fetching) }
    let identities = GitHubBranchIdentities(resolved: resolved, localBranches: facts.localBranches)
    let cached =
      facts.repo.flatMap { GitHubCache.shared.entry(for: $0.commonDir)?.branchPullRequests }
      ?? [:]
    let states = branches.map { branch -> (String, BranchPRState) in
      let ref: GitHubBranchRef
      switch identities.local(branch) {
      case .unverified: return (branch, .failed)
      case .notGitHub: return (branch, .loaded([]))
      case .ref(let identity): ref = identity
      }
      let fetched: BranchPRState
      switch branchPRFetches[ref.branch] {
      case .loaded(let prs): fetched = .loaded(prs)
      case .failed: fetched = cached[ref.branch].map(BranchPRState.loaded) ?? .failed
      case .fetching, nil: fetched = cached[ref.branch].map(BranchPRState.loaded) ?? .fetching
      }
      guard case .loaded(let prs) = fetched else { return (branch, fetched) }
      return (branch, .loaded(GitHubBranchPR.filter(prs, headedBy: ref)))
    }
    return Dictionary(uniqueKeysWithValues: states)
  }

  var landedBranchPRs: [String: [GitHubBranchPR]] {
    branchPRStates.compactMapValues { state in
      guard case .loaded(let prs) = state else { return nil }
      return prs
    }
  }

  static func worktreeBranches(of worktrees: [GitWorktree]) -> [String] {
    var seen: Set<String> = []
    return worktrees.filter { !$0.isMain }.compactMap(\.branch).filter { seen.insert($0).inserted }
  }

  func applyFetchedBranchPRs(head: String, _ fetched: [GitHubBranchPR]?) {
    guard branchPRFetches[head] == .fetching else { return }
    branchPRFetches[head] = fetched.map(BranchPRState.loaded) ?? .failed
    if let repo = facts.repo { startCleanProbe(repo, .changedTargets) }
    rebuild()
  }
}
