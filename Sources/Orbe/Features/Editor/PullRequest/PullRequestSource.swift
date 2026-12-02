import Foundation

/// worktree の今の PR と PR ごとの状態が GitHub に問い合わせる口。`gh(_:cache:)` は本物の gh を呼ぶ。見た目の検証と
/// テストは、これを差し替えて gh を起動しない。git は手元のリポジトリに直に問い合わせる（ネットに出るのは、コミットを
/// 名指しする fetch だけ）。
struct PullRequestSource {
  /// リポジトリ `repo` のブランチ `branch` の PR（→ `GitHubBranchPullRequestLookup`）。
  var branchPullRequests:
    (
      _ repo: GitRepo, _ branch: String,
      _ completion: @escaping (GitHubBranchPullRequests) -> Void
    ) -> Void
  /// ブランチが GitHub に在るか（→ `GitHubCLI.branchExists`）。
  var branchExists:
    (_ ref: GitHubBranchRef, _ completion: @escaping (Result<Bool, GitHubFailure>) -> Void)
      -> Void
  /// PR の中身（→ `GitHubCLI.pullRequestContent`）。
  var content:
    (
      _ id: GitHubItemID,
      _ completion: @escaping (Result<GitHubPullRequestContent, GitHubFailure>) -> Void
    ) -> Void
  /// 確認済みを付ける・外す（→ `GitHubCLI.setViewed`）。
  var setViewed:
    (
      _ viewed: Bool, _ paths: Set<String>, _ nodeID: String,
      _ completion: @escaping (GitHubViewedWrite) -> Void
    ) -> Void
  /// PR のレビューのやりとり（→ `GitHubCLI.pullRequestReview`）。
  var review:
    (
      _ id: GitHubItemID,
      _ completion: @escaping (Result<GitHubPullRequestReview, GitHubFailure>) -> Void
    ) -> Void
  /// レビューへの書き込み 1 つ（→ `GitHubCLI.writeReview`）。
  var writeReview:
    (
      _ write: GitHubReviewWrite, _ nodeID: String, _ pendingReview: String?,
      _ reviewedCommit: String, _ completion: @escaping (GitHubReviewWriteResult) -> Void
    ) -> Void
  /// スレッドへの返信 1 つ（→ `GitHubCLI.reply`）。
  var reply:
    (
      _ reply: GitHubReply, _ nodeID: String, _ pendingReview: String?,
      _ reviewedCommit: String, _ completion: @escaping (GitHubReplyResult) -> Void
    ) -> Void
  /// PR のレビューとチェックの結果（→ `GitHubCLI.pullRequestResults`）。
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
