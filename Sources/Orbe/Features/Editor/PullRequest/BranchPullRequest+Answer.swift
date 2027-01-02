import Foundation

extension BranchPullRequest {
  enum Unavailable: Equatable {
    case notGit
    case repositoryFailed(GitFailure)
    case detached
    case defaultBranch
    case ghMissing
    case ghUnauthed
    case notGitHub
    case unverified
    case failed(GitHubFailure)
  }

  enum Published: Equatable {
    case checking
    case yes
    case no
    case unknown
  }

  struct Creation: Equatable {
    let branch: String
    let ref: GitHubBranchRef
    var url: URL? { ref.pullRequestCreationURL }
    var published: Published
  }

  enum Answer: Equatable {
    case reading
    case unavailable(Unavailable)
    case noPullRequest(Creation)
    case pullRequest(PullRequestState)

    static func == (lhs: Answer, rhs: Answer) -> Bool {
      switch (lhs, rhs) {
      case (.reading, .reading): true
      case (.unavailable(let a), .unavailable(let b)): a == b
      case (.noPullRequest(let a), .noPullRequest(let b)): a == b
      case (.pullRequest(let a), .pullRequest(let b)): a === b
      default: false
      }
    }
  }

  enum Drift: Equatable {
    case inSync
    case diverged(ahead: Int, behind: Int)
    case differs
  }

  static func unavailable(_ reason: GitHubBranchPullRequestsUnavailable) -> Unavailable {
    switch reason {
    case .ghMissing: .ghMissing
    case .ghUnauthed: .ghUnauthed
    case .notGitHub: .notGitHub
    case .unverified: .unverified
    }
  }

  static func remote(of repository: GitHubRepoName, in ledger: GitHubRemoteLedger.Resolved?)
    -> String?
  {
    (ledger?.repositories ?? [:]).filter { $0.value == .github(repository) }.keys.sorted().first
  }
}
