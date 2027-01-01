import Foundation

@MainActor
final class WorktreeStartSourceProvider {
  let facts: WorktreeRepoFacts
  private let openLists: GitHubOpenLists
  var asksGitHub: () -> Bool = { false }
  private var openedRoot: String?
  private var recheck: () -> Void = {}

  init(facts: WorktreeRepoFacts, openLists: GitHubOpenLists) {
    self.facts = facts
    self.openLists = openLists
    facts.onChange = { [weak self] _ in self?.changed() }
  }

  func changed() {
    if openedRoot == nil, facts.hasLandedGit, asksGitHub() {
      let root = facts.worktreeBase
      openedRoot = root
      openLists.open(root: root)
      observeOpenLists(at: root)
    }
    recheck()
  }

  private func observeOpenLists(at root: String) {
    withObservationTracking {
      if let repo = openLists.roots[root]?.repo { _ = openLists.repositories[repo] }
    } onChange: { [weak self] in
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          guard let self else { return }
          self.observeOpenLists(at: root)
          self.recheck()
        }
      }
    }
  }

  func value<Value>(_ body: @escaping () -> Value?) async -> Value {
    await withCheckedContinuation { continuation in
      recheck = { [weak self] in
        guard let value = body() else { return }
        self?.recheck = {}
        continuation.resume(returning: value)
      }
      recheck()
    }
  }

  var planner: WorktreeStartPlanner {
    let queue = facts.repo?.worktreeQueueKey
    return WorktreeStartPlanner(
      branches: facts.branchPlanner,
      isBusy: { path in queue.map { GitWorktreeQueue.isBusy($0, at: path) } ?? false },
      localization: facts.localization)
  }

  var gitHub: GitHubOpenLists.Root? { openLists.roots[facts.worktreeBase] }

  func list(_ kind: GitHubItemKind) -> GitHubOpenLists.List {
    gitHub?.repo.flatMap { openLists.repositories[$0]?.list(kind) } ?? GitHubOpenLists.List()
  }

  func isFetching(_ kind: GitHubItemKind) -> Bool {
    switch gitHub?.resolution {
    case nil, .resolving: true
    case .unavailable: false
    case .resolved: list(kind).growing
    }
  }

  func gitHubFailure(_ kind: GitHubItemKind) -> String? {
    if case .unavailable(let reason) = gitHub?.resolution {
      return WorktreePaletteGitHubNote.unavailable(reason).text(facts.localization)
    }
    guard list(kind).failed else { return nil }
    return WorktreePaletteGitHubNote.failed(kind).text(facts.localization)
  }
}
