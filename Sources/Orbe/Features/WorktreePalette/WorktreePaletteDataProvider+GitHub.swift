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
    let heads: [GitHubBranchRef] = Self.worktreeBranches(of: facts.worktrees).compactMap { branch in
      guard case .ref(let ref) = identities.local(branch) else { return nil }
      return ref
    }
    let seen = Set(heads)
    branchPRFetches = branchPRFetches.filter { seen.contains($0.key) }
    let pending = heads.filter { branchPRFetches[$0] == nil }
    guard !pending.isEmpty else { return }
    for head in pending { branchPRFetches[head] = .fetching }
    gitHub.branchPullRequests(cwd: repo.root, heads: pending) { [weak self] head, fetched in
      switch fetched {
      case .loaded(let prs):
        GitHubCache.shared.setBranchPullRequests(prs, head: head, for: repo.commonDir)
      case .truncated:
        GitHubCache.shared.removeBranchPullRequests(head: head, for: repo.commonDir)
      case .failed: break
      }
      self?.applyFetchedBranchPRs(head: head, fetched)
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
    func cached(_ ref: GitHubBranchRef) -> BranchPRState? {
      facts.repo.flatMap { GitHubCache.shared.entry(for: $0.commonDir)?.branchPullRequests[ref] }
        .map(BranchPRState.loaded)
    }
    let states = branches.map { branch -> (String, BranchPRState) in
      let ref: GitHubBranchRef
      switch identities.local(branch) {
      case .unverified: return (branch, .failed)
      case .notGitHub: return (branch, .loaded([]))
      case .ref(let identity): ref = identity
      }
      switch branchPRFetches[ref] {
      case .loaded(let prs): return (branch, .loaded(prs))
      case .truncated: return (branch, .failed)
      case .failed: return (branch, cached(ref) ?? .failed)
      case .fetching, nil: return (branch, cached(ref) ?? .fetching)
      }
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

  func applyFetchedBranchPRs(head: GitHubBranchRef, _ fetched: GitHubBranchPRFetch) {
    guard branchPRFetches[head] == .fetching else { return }
    switch fetched {
    case .loaded(let prs): branchPRFetches[head] = .loaded(prs)
    case .truncated: branchPRFetches[head] = .truncated
    case .failed: branchPRFetches[head] = .failed
    }
    if let repo = facts.repo { startCleanProbe(repo, .changedTargets) }
    rebuild()
  }
}
