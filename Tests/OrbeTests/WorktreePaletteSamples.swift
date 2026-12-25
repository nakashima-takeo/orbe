import Foundation

@testable import Orbe

extension WorktreePaletteSource {
  static var staleSample: WorktreePaletteSource {
    .repository(
      .designSample { input in
        input.localBranches += [
          GitBranch(
            name: "release/0.9", relativeDate: "1d ago",
            upstream: WorktreePaletteRepository.upstream("release/0.9", ahead: 0, behind: 12)),
          GitBranch(
            name: "topic/diverged", relativeDate: "5d ago",
            upstream: WorktreePaletteRepository.upstream("topic/diverged", ahead: 2, behind: 5)),
        ]
      })
  }
}

extension WorktreePaletteItem {
  var label: String {
    switch kind {
    case .directory(let path): path
    case .main(let main): main.branch ?? main.path
    case .quickCreate(let name), .create(let name): name
    case .branch(let item): item.name
    case .issue(let item), .pullRequest(let item, _): "#\(item.number)"
    }
  }

  var sync: WorktreeBranchSync? {
    switch kind {
    case .main(let main): main.sync
    case .branch(let item): item.sync
    case .directory, .quickCreate, .create, .issue, .pullRequest: nil
    }
  }

  var destination: WorktreeDestination? {
    if case .branch(let item) = kind { return item.destination }
    return nil
  }

  var isMain: Bool {
    if case .main = kind { return true }
    return false
  }

  var isLocalBranch: Bool {
    if case .localBranch = destination { return true }
    return false
  }
}

extension WorktreePaletteModel {
  var baseFacts: WorktreeBaseFacts? { source.repository?.baseFacts }

  var labels: [String] { items.map(\.label) }
}

extension WorktreeBranchPlanner {
  func with(remoteFetchLanded: Bool) -> Self {
    WorktreeBranchPlanner(
      worktrees: worktrees, localBranches: localBranches, remoteBranches: remoteBranches,
      remoteFetchLanded: remoteFetchLanded, remoteListing: remoteListing,
      pushDefaultRemote: pushDefaultRemote, gitHubState: gitHubState,
      repositoryNames: repositoryNames, worktreeTemplate: newBranchRules.template,
      repoPath: newBranchRules.repoPath)
  }
}

extension GitHubOpenLists {
  static func idle() -> GitHubOpenLists {
    GitHubOpenLists(
      source: GitHubOpenLists.Source(
        defaultRepository: { _, _ in }, openItems: { _, _, _, _ in }, reviewRequests: { _, _ in }),
      viewer: GitHubViewer())
  }
}
