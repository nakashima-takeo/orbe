import Foundation

final class GitHubCache {
  static let shared = GitHubCache()

  struct Entry {
    var branchPullRequests: [String: [GitHubBranchPR]] = [:]
    var repositoryNames: [GitHubRepoName: GitHubRepositoryResolution] = [:]
  }

  private var entries: [String: Entry] = [:]

  func entry(for key: String) -> Entry? { entries[key] }

  func setRepositoryName(
    _ resolution: GitHubRepositoryResolution, for name: GitHubRepoName, key: String
  ) {
    entries[key, default: Entry()].repositoryNames[name] = resolution
  }

  func setBranchPullRequests(_ pullRequests: [GitHubBranchPR], head: String, for key: String) {
    entries[key, default: Entry()].branchPullRequests[head] = pullRequests
  }
}
