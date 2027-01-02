import Foundation

final class WorktreePaletteDataProvider {
  let facts: WorktreeRepoFacts
  private(set) weak var model: WorktreePaletteModel?
  var localization: LocalizationStore { facts.localization }
  let currentUsage: () -> WorktreeUsage
  private(set) var usage: WorktreeUsage
  // 端末ホストの一覧が届くまでは、動いているシェルの場所が分からない。
  private(set) var awaitsTabs: Bool
  let previousBase: String?
  var gitHub: GitHubCLI { facts.gitHub }
  let openLists: GitHubOpenLists
  let viewer: GitHubViewer
  var openListsRoot: String?

  var branchPRFetches: [GitHubBranchRef: BranchPRFetchState] = [:]
  var worktreeStatuses: [String: WorktreeStatusState] = [:]
  var statusGeneration = 0
  var cleanProbes: [String: WorktreeCleanPostPruneProbe]?
  var issuedProbeTargets: [String: [String]]?
  var probeGeneration = 0
  var probingPaths: [String: Int] = [:]
  private var branchNameGeneration = 0

  var classificationPending: Bool { classificationPending(branchPRStates) }

  func classificationPending(_ states: [String: BranchPRState]) -> Bool {
    guard facts.repo != nil else { return false }
    return cleanProbes == nil || !probingPaths.isEmpty || !cleanStatusPendingPaths.isEmpty
      || states.values.contains(.fetching)
  }

  init(
    cwd: String, model: WorktreePaletteModel, localization: LocalizationStore,
    worktreeTemplate: String, usage: @escaping () -> WorktreeUsage = { WorktreeUsage() },
    awaitsTabs: Bool = false, previousBase: String? = nil,
    runner: GitRunner = .shared, gitHub: GitHubCLI = .shared,
    openLists: GitHubOpenLists, viewer: GitHubViewer = .shared
  ) {
    facts = WorktreeRepoFacts(
      cwd: cwd, localization: localization, worktreeTemplate: worktreeTemplate, runner: runner,
      gitHub: gitHub)
    self.model = model
    currentUsage = usage
    self.usage = usage()
    self.awaitsTabs = awaitsTabs
    self.previousBase = previousBase
    self.openLists = openLists
    self.viewer = viewer
    facts.onChange = { [weak self] in self?.factsChanged($0) }
  }

  func load() { facts.load() }

  func tabsListed() {
    guard awaitsTabs else { return }
    awaitsTabs = false
    usage = currentUsage()
    if let repo = facts.repo, facts.remoteFetchLanded { startCleanProbe(repo, .all) }
    rebuild()
  }

  private func factsChanged(_ change: WorktreeRepoFacts.Change) {
    switch change {
    case .notOpened:
      rebuild()
    case .git(let classifying):
      openOpenLists()
      rebuild()
      guard let repo = facts.repo else { return }
      loadWorktreeStatuses(repo)
      if classifying { startCleanProbe(repo, .all) }
      loadBranchPullRequests(repo)
    case .gitHubProbed:
      if let repo = facts.repo { loadBranchPullRequests(repo) }
      rebuild()
    case .repositoryNamesResolved:
      applyResolvedRepository()
    }
  }

  func checkBranchName(_ name: String) {
    branchNameGeneration += 1
    let generation = branchNameGeneration
    GitRepo.checkBranchName(name, cwd: facts.cwd, runner: facts.runner) { [weak self] isValid in
      guard let self, generation == branchNameGeneration else { return }
      model?.applyBranchNameCheck(name, isValid: isValid)
    }
  }

  func rebuild() {
    guard let model else { return }
    switch facts.opening {
    case nil: return
    case .opened: guard facts.hasLandedGit else { return }
    case .outside: return model.setSource(.directory(facts.cwd))
    case .failed(let failure): return model.setSource(.failed(failure))
    }
    let prStates = branchPRStates
    let rows = cleanProbes.map { postPrune in
      WorktreeCleanClassifier.rows(
        WorktreeCleanClassifier.Input(
          worktrees: cleanWorktrees, localBranches: facts.localBranches,
          branchPRStates: prStates, probes: cleanProbeInputs(postPrune),
          probingPaths: Set(probingPaths.keys).union(cleanStatusPendingPaths),
          occupancies: usage.occupancies))
    }
    model.classificationPending = classificationPending(prStates)
    model.classification = rows
    let planner = facts.branchPlanner
    model.setSource(
      .repository(
        WorktreePaletteRepository(
          name: (facts.worktreeBase as NSString).lastPathComponent, branches: branchList(),
          baseFacts: baseFacts, baseCandidates: baseCandidates,
          defaultBranch: facts.defaultBranchName, planner: planner,
          gitHub: gitHubSnapshot(
            planner: planner, worktreePullRequests: worktreePullRequests(prStates)))))
  }

  private func worktreePullRequests(_ states: [String: BranchPRState])
    -> [WorktreeBranchKey: WorktreeBranchPRSummary]
  {
    var out: [WorktreeBranchKey: WorktreeBranchPRSummary] = [:]
    for (branch, state) in states {
      guard case .loaded(let prs) = state,
        let summary = WorktreeBranchPRSummary(WorktreeBranchPullRequests(prs))
      else { continue }
      out[.local(branch)] = summary
    }
    return out
  }

  private func cleanProbeInputs(_ postPrune: [String: WorktreeCleanPostPruneProbe])
    -> [String: WorktreeCleanProbe]
  {
    let statuses = landedWorktreeStatuses
    return Dictionary(
      uniqueKeysWithValues: postPrune.map { path, probe in
        (path, WorktreeCleanProbe(status: statuses[path], probe))
      })
  }

  private var baseFacts: WorktreeBaseFacts {
    let known = Set(facts.localBranches.map(\.name)).union(facts.remoteBranches.map(\.name))
    return WorktreeBaseFacts(
      previous: previousBase.flatMap { known.contains($0) ? $0 : nil },
      defaultBranch: facts.defaultBranchName,
      current: facts.currentWorktree?.checkedOutBranch)
  }

  private var baseCandidates: [WorktreeBaseCandidate] {
    facts.localBranches.map {
      .init(name: $0.name, relativeDate: $0.relativeDate, isRemote: false)
    }
      + facts.remoteBranches.map {
        .init(name: $0.name, relativeDate: $0.relativeDate, isRemote: true)
      }
  }
}
