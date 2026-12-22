import Foundation

/// 作業を始める対象。
enum WorktreeBranchSubject: Equatable {
  /// Issue の作業ブランチ `issue/<番号>`。
  case issue(GitHubItemID)
  /// PR の head のブランチ。head が nil なら head のリポジトリが消えている。
  case pullRequest(number: Int, head: GitHubBranchRef?)
}

extension WorktreeBranchSubject {
  /// `repo` の open 一覧の項目から。Issue はそのリポジトリと番号、PR は番号と head。Issue の ID（`GitHubItemID`）を
  /// 作れなければ nil。
  init?(_ item: GitHubOpenItem, in repo: GitHubRepoName) {
    if let pullRequest = item.pullRequest {
      self = .pullRequest(number: item.number, head: pullRequest.head)
    } else {
      guard let id = GitHubItemID(repo: repo.value, number: item.number) else { return nil }
      self = .issue(id)
    }
  }
}

/// ブランチを手元で扱えない理由。
enum WorktreeBranchUnavailable: Equatable {
  /// そのリポジトリを指す remote が手元に無い。
  case noRemote(GitHubRepoName)
  /// PR の head のリポジトリが消えている。
  case headRepositoryGone
  /// 同名のローカルブランチが、PR の head と同じブランチと確かめられない。
  case localBranchUnverified(String)
  /// PR のブランチが手元に無く、取りに行ける remote も無い。
  case notFound(String)
  /// 名前が既存のブランチとぶつかるか、作成先に既に worktree があって作れない。
  case cannotCreate(String)
}

/// GitHub のあるリポジトリのあるブランチを、手元でどう扱えるか。
enum WorktreeBranchTarget: Equatable {
  /// まだ決まらない（remote の正式名・gh の確認・提示時の fetch の着地を待っている）。
  case pending
  case unavailable(WorktreeBranchUnavailable)
  /// そのブランチ。`remotes` はそのブランチを探す手元の remote（探す順）。
  case branch(name: String, pullRequest: Int?, remotes: [String])
}

/// 用意の仕方。
enum WorktreeBranchPlan: Equatable {
  case pending
  case unavailable(WorktreeBranchUnavailable)
  /// 今ある行き先を開く（worktree・ローカルブランチ・リモートブランチ）。
  case open(WorktreeDestination)
  /// 名前のブランチをベースから新しく作る。
  case create(name: String)
}

extension WorktreeRepoFacts {
  /// 今の事実の、行き先の決め方の材料（値のコピー）。リポジトリの中で読む前提（git の外かは
  /// `isOutsideRepository` で呼び手が先に知る）。
  var branchPlanner: WorktreeBranchPlanner {
    WorktreeBranchPlanner(
      worktrees: worktrees, localBranches: localBranches, remoteBranches: remoteBranches,
      remoteFetchLanded: remoteFetchLanded, remoteListing: remoteListing,
      pushDefaultRemote: pushDefaultRemote, gitHubState: probedGitHubState,
      repositoryNames: cachedRepositoryNames, worktreeTemplate: worktreeTemplate,
      repoPath: worktreeBase)
  }
}
