import Foundation

final class GitHubCache {
  static let shared = GitHubCache()

  struct Entry {
    var branchPullRequests: [GitHubBranchRef: [GitHubBranchPR]] = [:]
    var repositoryNames: [GitHubRepoName: GitHubRepositoryResolution] = [:]
  }

  private var entries: [String: Entry] = [:]

  func entry(for key: String) -> Entry? { entries[key] }

  func setRepositoryName(
    _ resolution: GitHubRepositoryResolution, for name: GitHubRepoName, key: String
  ) {
    entries[key, default: Entry()].repositoryNames[name] = resolution
  }

  func setBranchPullRequests(
    _ pullRequests: [GitHubBranchPR], head: GitHubBranchRef, for key: String
  ) {
    entries[key, default: Entry()].branchPullRequests[head] = pullRequests
  }

  func removeBranchPullRequests(head: GitHubBranchRef, for key: String) {
    entries[key]?.branchPullRequests.removeValue(forKey: head)
  }
}
