import Foundation

struct PullRequestSource {
  var branchPullRequests:
    (
      _ repo: GitRepo, _ branch: String,
      _ completion: @escaping (GitHubBranchPullRequests) -> Void
    ) -> Void
  var branchExists:
    (_ ref: GitHubBranchRef, _ completion: @escaping (Result<Bool, GitHubFailure>) -> Void)
      -> Void
  var content:
    (
      _ id: GitHubItemID,
      _ completion: @escaping (Result<GitHubPullRequestContent, GitHubFailure>) -> Void
    ) -> Void
  var setViewed:
    (
      _ viewed: Bool, _ paths: Set<String>, _ nodeID: String,
      _ completion: @escaping (GitHubViewedWrite) -> Void
    ) -> Void
  var review:
    (
      _ id: GitHubItemID,
      _ completion: @escaping (Result<GitHubPullRequestReview, GitHubFailure>) -> Void
    ) -> Void
  var writeReview:
    (
      _ write: GitHubReviewWrite, _ nodeID: String, _ pendingReview: String?,
      _ reviewedCommit: String, _ completion: @escaping (GitHubReviewWriteResult) -> Void
    ) -> Void
  var reply:
    (
      _ reply: GitHubReply, _ nodeID: String, _ pendingReview: String?,
      _ reviewedCommit: String, _ completion: @escaping (GitHubReplyResult) -> Void
    ) -> Void
  var results:
    (
      _ id: GitHubItemID,
      _ completion: @escaping (Result<GitHubPullRequestResults, GitHubFailure>) -> Void
    ) -> Void

  static func gh(_ cli: GitHubCLI = .shared, cache: GitHubCache = .shared) -> PullRequestSource {
    PullRequestSource(
      branchPullRequests: { repo, branch, completion in
        GitHubBranchPullRequestLookup(gitHub: cli, cache: cache).lookup(
          repo, branches: [branch], completion: completion)
      },
      branchExists: { cli.branchExists($0, completion: $1) },
      content: { cli.pullRequestContent($0, completion: $1) },
      setViewed: { cli.setViewed($0, paths: $1, pullRequest: $2, completion: $3) },
      review: { cli.pullRequestReview($0, completion: $1) },
      writeReview: {
        cli.writeReview(
          $0, pullRequest: $1, pendingReview: $2, reviewedCommit: $3, completion: $4)
      },
      reply: {
        cli.reply($0, pullRequest: $1, pendingReview: $2, reviewedCommit: $3, completion: $4)
      },
      results: { cli.pullRequestResults($0, completion: $1) })
  }
}
