import Foundation

extension WorktreeStartSourceProvider {
  func prepare(
    _ id: String, by creation: WorktreeDeviceCreation, setTitle: @MainActor (String) -> Void
  ) async -> WorktreeRepoFacts.DirectoryResolution {
    guard let source = WorktreeStartSource(id: id) else {
      return .failed(facts.localization.string(.conversationStartSourceNotFound))
    }
    asksGitHub = { [weak self] in
      guard let self, case .item(let kind, let number) = source else { return false }
      return self.item(kind, number) == nil
    }
    facts.load()
    let stopped = { (reason: L10nKey?) in reason.map(self.facts.localization.string) }
    let plan = await value {
      stopped(creation.stopReason).map(WorktreeStartPlan.unavailable) ?? self.plan(for: source)
    }
    if let title = title(of: source) { setTitle(title) }
    switch plan {
    case .unavailable(let reason): return .failed(reason)
    case .ready(let destination):
      var resolution: WorktreeRepoFacts.DirectoryResolution?
      facts.prepareLatestDirectory(for: destination) { [weak self] in
        resolution = $0
        self?.changed()
      }
      return await value {
        resolution
          ?? stopped(creation.stopReasonBeforeMaking)
          .map(WorktreeRepoFacts.DirectoryResolution.failed)
      }
    }
  }

  func discard(_ creation: WorktreeDeviceCreation) async -> [String] {
    guard let repo = facts.repo else { return [] }
    return await withCheckedContinuation { continuation in
      creation.discard(from: repo, localization: facts.localization) {
        continuation.resume(returning: $0)
      }
    }
  }

  private func plan(for source: WorktreeStartSource) -> WorktreeStartPlan? {
    switch facts.opening {
    case nil: return nil
    case .opened: break
    case .outside:
      return .unavailable(facts.localization.string(.worktreePaletteErrNotGitRepo))
    case .failed(let failure): return .unavailable(failure.text(facts.localization))
    }
    guard facts.hasLandedGit else { return nil }
    switch source {
    case .newBranch: return facts.remoteFetchLanded ? planner.newBranch(at: Date()) : nil
    case .localBranch(let name): return planner.localBranch(named: name)
    case .remoteBranch(let name): return planner.remoteBranch(named: name)
    case .item(let kind, let number):
      if let repo = gitHub?.repo, let item = item(kind, number) {
        return planner.plan(for: item, in: repo)
      }
      if isFetching(kind) { return nil }
      return gitHubFailure(kind).map(WorktreeStartPlan.unavailable) ?? planner.notFound
    }
  }

  private func title(of source: WorktreeStartSource) -> String? {
    switch source {
    case .newBranch: nil
    case .localBranch(let name), .remoteBranch(let name): name
    case .item(let kind, let number): item(kind, number)?.title
    }
  }

  private func item(_ kind: GitHubItemKind, _ number: Int) -> GitHubOpenItem? {
    list(kind).items?.first { $0.number == number }
  }
}
