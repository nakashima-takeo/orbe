import Foundation

enum CleanProbeScope {
  case all
  case changedTargets
}

extension WorktreePaletteDataProvider {

  var cleanWorktrees: [GitWorktree] {
    var seen: Set<String> = []
    return facts.worktrees.filter { seen.insert($0.path).inserted }
  }

  func startCleanProbe(_ repo: GitRepo, _ scope: CleanProbeScope) {
    guard !awaitsTabs else { return }
    let worktrees = cleanWorktrees
    let extra = WorktreeCleanClassifier.extraContainmentTargets(
      worktrees: worktrees, branchPullRequests: landedBranchPRs,
      remoteBranchNames: Set(facts.remoteBranches.map(\.name)),
      defaultBranch: facts.defaultBranchName)
    let prober = WorktreeCleanProber(
      repo: repo, defaultBranch: facts.defaultBranchName, extraContainmentTargets: extra)
    let inputs = Dictionary(
      uniqueKeysWithValues: worktrees.map { ($0.path, prober.targets(for: $0.path)) })
    let stale: [GitWorktree]
    switch scope {
    case .all:
      stale = worktrees
      issuedProbeTargets = inputs
      probeGeneration += 1
    case .changedTargets:
      guard var ledger = issuedProbeTargets else { return }
      stale = worktrees.filter { inputs[$0.path] != ledger[$0.path] }
      guard !stale.isEmpty else { return }
      for worktree in stale { ledger[worktree.path] = inputs[worktree.path] }
      issuedProbeTargets = ledger
    }
    for worktree in stale { probingPaths[worktree.path, default: 0] += 1 }
    let generation = probeGeneration
    prober.probe(worktrees: stale, occupancies: usage.occupancies) { [weak self] probes in
      guard let self else { return }
      for worktree in stale { self.finishProbe(at: worktree.path) }
      if generation == self.probeGeneration {
        var merged = (self.cleanProbes ?? [:]).filter { self.issuedProbeTargets?[$0.key] != nil }
        for (path, probe) in probes where inputs[path] == self.issuedProbeTargets?[path] {
          merged[path] = probe
        }
        self.cleanProbes = merged
      }
      self.rebuild()
    }
  }

  private func finishProbe(at path: String) {
    guard let count = probingPaths[path] else { return }
    if count <= 1 {
      probingPaths.removeValue(forKey: path)
    } else {
      probingPaths[path] = count - 1
    }
  }
}
