import Foundation

enum BranchPRFetchState: Equatable {
  case fetching
  case loaded([GitHubBranchPR])
  case failed(allowCache: Bool)
}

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
    let cache = GitHubCache.shared
    let key = repo.commonDir
    let generations = Dictionary(
      uniqueKeysWithValues: pending.map { head in
        branchPRFetches[head] = .fetching
        return (head, cache.beginBranchPullRequestsFetch(head: head, for: key))
      })
    let batch = GitHubBranchPRBatch(
      heads: pending, repositoryNames: facts.cachedRepositoryNames, mode: .allWithOpenFallback)
    batch.fetch(cwd: repo.root, using: gitHub) { [weak self] head, results in
      guard let generation = generations[head] else { return }
      let fetched = Self.merge(results)
      if case .loaded(let prs) = fetched {
        cache.setBranchPullRequests(prs, head: head, for: key, generation: generation)
      } else if case .failed(allowCache: false) = fetched {
        cache.removeBranchPullRequests(head: head, for: key, generation: generation)
      }
      self?.applyFetchedBranchPRs(head: head, fetched)
    }
  }

  private static func merge(_ results: [GitHubBranchPRFetch]) -> BranchPRFetchState {
    var prs: [GitHubBranchPR] = []
    var failed = false
    for result in results {
      switch result {
      case .truncated: return .failed(allowCache: false)
      case .failed(_, let hadOpenPR):
        if hadOpenPR { return .failed(allowCache: false) }
        failed = true
      case .loaded(let loaded): prs.append(contentsOf: loaded)
      }
    }
    if failed { return .failed(allowCache: !prs.contains { $0.state == "OPEN" }) }
    return .loaded(prs.sorted { ($0.createdAt ?? "") > ($1.createdAt ?? "") })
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
      case .failed(let allowCache): return (branch, allowCache ? (cached(ref) ?? .failed) : .failed)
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

  func applyFetchedBranchPRs(head: GitHubBranchRef, _ fetched: BranchPRFetchState) {
    guard branchPRFetches[head] == .fetching else { return }
    branchPRFetches[head] = fetched
    if let repo = facts.repo { startCleanProbe(repo, .changedTargets) }
    rebuild()
  }
}
