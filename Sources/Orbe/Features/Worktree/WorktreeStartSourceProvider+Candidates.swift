import Foundation
import OrbeRemoteWire

extension WorktreeStartSourceProvider {
  private static let refreshLimit: TimeInterval = 10
  private static let candidateLimit = 500

  private struct Listing {
    var sources: StartSources
    var isDecided: Bool
  }

  func localCandidates() async throws(GitFailure) -> StartSources {
    facts.loadLocalGit()
    return try await value {
      self.candidates { self.facts.hasLandedGit ? self.listing().sources : nil }
    }.get()
  }

  func refreshedCandidates(clock: TimerClock) async throws(GitFailure) -> StartSources {
    asksGitHub = { true }
    facts.load()
    var isOverdue = false
    let cancel = clock.schedule(clock.now() + Self.refreshLimit, .main) { [weak self] in
      isOverdue = true
      self?.changed()
    }
    defer { cancel() }
    return try await value {
      self.candidates(isOverdue: isOverdue) {
        guard isOverdue || self.hasFetched else { return nil }
        var listing = self.listing()
        guard isOverdue || listing.isDecided else { return nil }
        self.addMessages(to: &listing.sources)
        return listing.sources
      }
    }.get()
  }

  private func candidates(
    isOverdue: Bool = false, whenOpened sources: () -> StartSources?
  ) -> Result<StartSources, GitFailure>? {
    switch facts.opening {
    case nil: return isOverdue ? .failure(.timedOut) : nil
    case .opened: return sources().map(Result.success)
    case .outside:
      let message = facts.localization.string(.worktreePaletteErrNotGitRepo)
      return .success(StartSources(branches: .init(message: message)))
    case .failed(let failure): return .failure(failure)
    }
  }

  private var hasFetched: Bool {
    facts.remoteFetchLanded && !isFetching(.issue) && !isFetching(.pr)
  }

  private func listing() -> Listing {
    let planner = planner
    let issues = items(.issue, planner)
    let pullRequests = items(.pr, planner)
    let sources = StartSources(
      newBranch: newBranch(planner), branches: .init(items: branches(planner)),
      issues: .init(items: issues.items), pullRequests: .init(items: pullRequests.items))
    return Listing(sources: sources, isDecided: issues.isDecided && pullRequests.isDecided)
  }

  private func newBranch(_ planner: WorktreeStartPlanner) -> StartSources.NewBranch? {
    guard facts.hasLandedGit, case .ready = planner.newBranch(at: Date()) else { return nil }
    return StartSources.NewBranch(id: WorktreeStartSource.newBranch.id)
  }

  private func branches(_ planner: WorktreeStartPlanner) -> [StartSources.Branch] {
    func branch(
      _ source: WorktreeStartSource, _ name: String, _ plan: WorktreeStartPlan?
    ) -> StartSources.Branch? {
      if case .unavailable = plan { return nil }
      return StartSources.Branch(
        id: source.id, title: name, hasWorktree: plan?.hasWorktree ?? false)
    }
    let local = facts.localBranches.lazy.compactMap {
      branch(.localBranch($0.name), $0.name, planner.plan(for: $0))
    }.prefix(Self.candidateLimit)
    let remote = facts.remoteBranches.lazy.compactMap {
      branch(.remoteBranch($0.name), $0.name, planner.plan(for: $0))
    }.prefix(Self.candidateLimit)
    return Array((Array(local) + Array(remote)).prefix(Self.candidateLimit))
  }

  private func items(
    _ kind: GitHubItemKind, _ planner: WorktreeStartPlanner
  ) -> (items: [StartSources.Item], isDecided: Bool) {
    var items: [StartSources.Item] = []
    var isDecided = true
    guard let repo = gitHub?.repo else { return (items, isDecided) }
    for item in list(kind).items ?? [] where items.count < Self.candidateLimit {
      let plan = planner.plan(for: item, in: repo)
      if case .unavailable = plan { continue }
      guard let id = GitHubItemID(repo: repo.value, number: item.number) else { continue }
      if plan == nil { isDecided = false }
      items.append(
        StartSources.Item(
          id: WorktreeStartSource.item(kind, item.number).id, number: item.number,
          title: item.title, hasWorktree: plan?.hasWorktree ?? false,
          prompt: WorktreeFirstInput.text(
            for: WorktreeFirstInput.Subject(item: id, kind: kind), l10n: facts.localization)))
    }
    return (items, isDecided)
  }

  private func addMessages(to sources: inout StartSources) {
    let overdue = facts.localization.string(.startSourcesOverdue)
    if !facts.remoteFetchLanded { sources.branches.message = overdue }
    sources.issues.message = isFetching(.issue) ? overdue : gitHubFailure(.issue)
    sources.pullRequests.message = isFetching(.pr) ? overdue : gitHubFailure(.pr)
  }
}
