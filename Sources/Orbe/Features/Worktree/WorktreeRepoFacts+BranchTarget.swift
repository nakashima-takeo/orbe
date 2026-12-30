import Foundation

enum WorktreeBranchSubject: Equatable {
  case issue(GitHubItemID)
  case pullRequest(number: Int, head: GitHubBranchRef?)
}

extension WorktreeBranchSubject {
  init?(_ item: GitHubOpenItem, in repo: GitHubRepoName) {
    if let pullRequest = item.pullRequest {
      self = .pullRequest(number: item.number, head: pullRequest.head)
    } else {
      guard let id = GitHubItemID(repo: repo.value, number: item.number) else { return nil }
      self = .issue(id)
    }
  }
}

enum WorktreeBranchUnavailable: Equatable {
  case noRemote(GitHubRepoName)
  case headRepositoryGone
  case localBranchUnverified(String)
  case notFound(String)
  case cannotCreate(String)
  case worktreePathOccupied(path: String, branch: String?)
}

enum WorktreeBranchTarget: Equatable {
  case pending
  case unavailable(WorktreeBranchUnavailable)
  case branch(name: String, pullRequest: Int?, remotes: [String])
}

enum WorktreeBranchPlan: Equatable {
  case pending
  case unavailable(WorktreeBranchUnavailable)
  case open(WorktreeDestination)
  case create(name: String)
}

extension WorktreeRepoFacts {
  var branchPlanner: WorktreeBranchPlanner {
    WorktreeBranchPlanner(
      worktrees: worktrees, localBranches: localBranches, remoteBranches: remoteBranches,
      remoteFetchLanded: remoteFetchLanded, remoteListing: remoteListing,
      pushDefaultRemote: pushDefaultRemote, gitHubState: probedGitHubState,
      repositoryNames: cachedRepositoryNames, worktreeTemplate: worktreeTemplate,
      repoPath: worktreeBase)
  }
}
