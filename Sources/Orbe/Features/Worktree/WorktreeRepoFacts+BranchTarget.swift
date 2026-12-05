import Foundation

/// 作業を始める対象。
enum WorktreeBranchSubject: Equatable {
  /// Issue の作業ブランチ `issue/<番号>`。
  case issue(GitHubItemID)
  /// PR の head のブランチ。head が nil なら head のリポジトリが消えている。
  case pullRequest(number: Int, head: GitHubBranchRef?)
  /// 名指しのブランチ。リポジトリが nil なら origin のリポジトリのブランチ。
  case named(String, in: GitHubRepoName?)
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

  /// 用意（`prepareDirectory`）に渡す行き先。作るときのベースは呼び手が決定の時点で渡す。決まらない・扱えないなら nil。
  func destination(base: WorktreeBase) -> WorktreeDestination? {
    switch self {
    case .pending, .unavailable: nil
    case .open(let destination): destination
    case .create(let name): .newBranch(name: name, base: base)
    }
  }
}

/// 事実の層の今の値から、行き先の決め方の材料を組み、Issue・PR・名指しのブランチの用意の仕方をそこへ委ねる。
/// リポジトリの中で呼ぶ前提（git の外かは `isOutsideRepository` で呼び手が先に知る）。
extension WorktreeRepoFacts {
  /// 今の事実の、決め方の材料（値のコピー）。
  var branchPlanner: WorktreeBranchPlanner {
    WorktreeBranchPlanner(
      worktrees: worktrees, localBranches: localBranches, remoteBranches: remoteBranches,
      remoteFetchLanded: remoteFetchLanded, remoteListing: remoteListing,
      pushDefaultRemote: pushDefaultRemote, gitHubState: probedGitHubState,
      repositoryNames: cachedRepositoryNames, worktreeTemplate: worktreeTemplate,
      repoPath: worktreeBase)
  }

  /// 今の事実での、対象の用意の仕方。
  func plan(for subject: WorktreeBranchSubject) -> WorktreeBranchPlan {
    branchPlanner.plan(for: subject)
  }

  /// 今の事実での、対象のブランチ。
  func branchTarget(_ subject: WorktreeBranchSubject) -> WorktreeBranchTarget {
    branchPlanner.branchTarget(subject)
  }

  /// `repo` を指す remote が手元にあるか。まだ分からなければ nil。
  func hasRemote(for repo: GitHubRepoName) -> Bool? {
    branchPlanner.hasRemote(for: repo)
  }
}
