import Foundation

final class GitHubCache {
  static let shared = GitHubCache()

  struct Entry {
    var branchPullRequests: [GitHubBranchRef: [GitHubBranchPR]] = [:]
    var repositoryNames: [GitHubRepoName: GitHubRepositoryResolution] = [:]
    private var issued: [GitHubBranchRef: UInt64] = [:]
    private var applied: [GitHubBranchRef: UInt64] = [:]

    fileprivate mutating func beginFetch(_ head: GitHubBranchRef) -> UInt64 {
      let generation = issued[head, default: 0] + 1
      issued[head] = generation
      return generation
    }

    fileprivate mutating func apply(
      _ pullRequests: [GitHubBranchPR]?, head: GitHubBranchRef, generation: UInt64?
    ) {
      if let generation {
        let appliedGeneration = applied[head, default: 0]
        if generation < appliedGeneration { return }
        applied[head] = generation
      }
      branchPullRequests[head] = pullRequests
    }
  }

  private var entries: [String: Entry] = [:]

  func entry(for key: String) -> Entry? { entries[key] }

  func setRepositoryName(
    _ resolution: GitHubRepositoryResolution, for name: GitHubRepoName, key: String
  ) {
    entries[key, default: Entry()].repositoryNames[name] = resolution
  }

  func beginBranchPullRequestsFetch(head: GitHubBranchRef, for key: String) -> UInt64 {
    entries[key, default: Entry()].beginFetch(head)
  }

  func setBranchPullRequests(
    _ pullRequests: [GitHubBranchPR], head: GitHubBranchRef, for key: String,
    generation: UInt64? = nil
  ) {
    entries[key, default: Entry()].apply(pullRequests, head: head, generation: generation)
  }

  func removeBranchPullRequests(
    head: GitHubBranchRef, for key: String, generation: UInt64? = nil
  ) {
    entries[key, default: Entry()].apply(nil, head: head, generation: generation)
  }
}
