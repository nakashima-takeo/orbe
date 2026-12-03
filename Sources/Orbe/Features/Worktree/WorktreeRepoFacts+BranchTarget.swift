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

/// 対象から手元のブランチと用意の仕方を決める。対象・git の一覧・remote の台帳の事実から 1 つの値を導き、
/// タスクにもパレットにも依らない。リポジトリの中で呼ぶ前提（git の外かは `isOutsideRepository` で呼び手が先に知る）。
extension WorktreeRepoFacts {
  /// remote の台帳の中で、あるリポジトリを指す remote。
  private enum RemoteMatch {
    case matched([String])
    /// まだ分からない（URL から読んだ名前では一致せず、正式名の答えを待っている）。
    case pending
    case none
  }

  /// 手元のローカルブランチが、PR の head と同じ GitHub のブランチか。
  private enum HeadMatch {
    case same, unverified
    /// まだ分からない（gh の確認か remote の正式名を待っている）。
    case pending
  }

  /// 今の事実での、対象の用意の仕方。
  func plan(for subject: WorktreeBranchSubject) -> WorktreeBranchPlan {
    Self.plan(
      for: branchTarget(subject), worktrees: worktrees, localBranches: localBranches,
      remoteBranches: remoteBranches, newBranchRules: newBranchRules)
  }

  /// 対象のブランチ。決まる順は、対象が手元のリポジトリから扱えるか → そのブランチが手元にあるか（無ければ
  /// 提示時の fetch の着地まで決めない）。
  func branchTarget(_ subject: WorktreeBranchSubject) -> WorktreeBranchTarget {
    awaitingFetch(resolvedBranchTarget(subject))
  }

  /// `repo` を指す remote が手元にあるか。まだ分からなければ nil。
  func hasRemote(for repo: GitHubRepoName) -> Bool? {
    switch remotes(of: repo) {
    case .matched: true
    case .none: false
    case .pending: nil
    }
  }

  /// ブランチの行き先 → 用意の仕方。worktree → ローカルブランチ → `remotes` のブランチの順に、今の列挙から
  /// 探す。PR のブランチが手元に無くても、そのリポジトリを指す origin 以外の remote があれば、その remote の
  /// ブランチを開く——Orbe が裏で fetch するのは origin だけなので、手元に無いことは「無い」の根拠にならない
  /// （作成の直前に fetch する。`createWorktree`）。PR でないときは、作成の規則（`WorktreeNewBranchRules`）が
  /// 名前を許せば新しく作る。
  static func plan(
    for target: WorktreeBranchTarget, worktrees: [GitWorktree], localBranches: [GitBranch],
    remoteBranches: [GitBranch], newBranchRules: WorktreeNewBranchRules?
  ) -> WorktreeBranchPlan {
    switch target {
    case .pending:
      return .pending
    case .unavailable(let reason):
      return .unavailable(reason)
    case .branch(let name, let pullRequest, let remotes):
      if let worktree = worktrees.first(where: { $0.branch == name }) {
        return .open(.directory(path: worktree.path))
      }
      if localBranches.contains(where: { $0.name == name }) {
        return .open(.localBranch(name: name))
      }
      let remote = remotes.lazy.map { "\($0)/\(name)" }.first { remote in
        remoteBranches.contains { $0.name == remote }
      }
      if let remote { return .open(.remoteBranch(name: remote, existingWorktree: nil)) }
      guard pullRequest == nil else {
        guard let other = remotes.first(where: { $0 != WorktreeBranchSync.trustedRemote }) else {
          return .unavailable(.notFound(name))
        }
        return .open(.remoteBranch(name: "\(other)/\(name)", existingWorktree: nil))
      }
      guard newBranchRules?.allows(name) == true else { return .unavailable(.cannotCreate(name)) }
      return .create(name: name)
    }
  }

  /// 提示時の fetch がまだ着地していなければ、手元に無いブランチは fetch で現れうる。今決めると、PR は「手元に無い」
  /// に決まり、Issue は新規作成に決まって push 済みのブランチと分岐してしまう。
  private func awaitingFetch(_ target: WorktreeBranchTarget) -> WorktreeBranchTarget {
    guard case .branch(let name, _, let remotes) = target, !remoteFetchLanded,
      !hasBranch(name, on: remotes)
    else { return target }
    return .pending
  }

  /// 名前のブランチが、ローカルブランチ（worktree のブランチを含む）か、探す順で origin までの `remotes` の
  /// リモートブランチとして手元にあるか。origin より後ろの remote にだけあるブランチは、手元にあるとみなさない——
  /// 着地した fetch で origin に現れれば、そちらが先に選ばれる。
  private func hasBranch(_ name: String, on remotes: [String]) -> Bool {
    if localBranches.contains(where: { $0.name == name }) { return true }
    for remote in remotes {
      if remoteBranches.contains(where: { $0.name == "\(remote)/\(name)" }) { return true }
      if remote == WorktreeBranchSync.trustedRemote { return false }
    }
    return false
  }

  private func resolvedBranchTarget(_ subject: WorktreeBranchSubject) -> WorktreeBranchTarget {
    switch subject {
    case .issue(let item):
      return workBranchTarget("issue/\(item.number)", in: item.repo)
    case .pullRequest(_, nil):
      return .unavailable(.headRepositoryGone)
    case .pullRequest(let number, let head?):
      let target = branchTarget(head.branch, in: head.repo, pullRequest: number)
      // 同じ名前のローカルブランチ（worktree のブランチを含む）は、別のリポジトリ（fork の main 等）のもの
      // かもしれない。head と同じ GitHub のブランチのときだけ使う（探す順はローカルブランチが先なので、違うと
      // 分かったまま進めると別のブランチを開く）。
      guard case .branch = target, localBranches.contains(where: { $0.name == head.branch })
      else { return target }
      switch localBranch(head.branch, matches: head) {
      case .same: return target
      case .unverified: return .unavailable(.localBranchUnverified(head.branch))
      case .pending: return .pending
      }
    case .named(let name, let repo?):
      return workBranchTarget(name, in: repo)
    case .named(let name, nil):
      return .branch(
        name: name, pullRequest: nil,
        remotes: pushRemoteFirst([GitHubRemoteLedger.Resolved.defaultRemote]))
    }
  }

  /// Issue・名指しのブランチ。利用者が作って push する作業ブランチなので、新しいブランチの push 先の remote を
  /// 先頭に、そのリポジトリを指す remote も続けて探す（fork の構成では両者が違う）。push 先があっても、そのリポジトリを
  /// 指す remote が無ければ扱えない（無関係なリポジトリの対象からブランチを切らない）。
  private func workBranchTarget(_ name: String, in repo: GitHubRepoName) -> WorktreeBranchTarget {
    let target = branchTarget(name, in: repo, pullRequest: nil)
    guard case .branch(_, _, let remotes) = target else { return target }
    return .branch(name: name, pullRequest: nil, remotes: pushRemoteFirst(remotes))
  }

  /// `remotes` の先頭に、新しいブランチの push 先の remote を置く。
  private func pushRemoteFirst(_ remotes: [String]) -> [String] {
    guard let push = newBranchPushRemote else { return remotes }
    return [push] + remotes.filter { $0 != push }
  }

  /// まだ無いブランチを作って push したときに git が選ぶ remote（`remote.pushDefault`、無ければ origin）。既にある
  /// ブランチの同一性（`GitHubBranchIdentities`）が push 先で決まるのと同じ見方。remote の一覧に無い名前（URL の
  /// 直書き・消した remote）なら nil。
  private var newBranchPushRemote: String? {
    guard case .read(let remotes) = remoteListing else { return nil }
    let name = pushDefaultRemote ?? GitHubRemoteLedger.Resolved.defaultRemote
    return remotes[name] != nil ? name : nil
  }

  /// ローカルブランチの同一性（`GitHubBranchIdentities`。⌘T の clean と PR の自動の結び付けも同じ規則で求める）が
  /// `head` と等しいか。gh が使えないと決まったら、PR の自動の結び付けと同じく確かめられないものとして扱う。
  private func localBranch(_ name: String, matches head: GitHubBranchRef) -> HeadMatch {
    guard let probed = probedGitHubState else { return .pending }
    guard probed == .ready else { return .unverified }
    guard case .settled(let resolved) = remoteLedger else { return .pending }
    let identity = GitHubBranchIdentities(resolved: resolved, localBranches: localBranches)
      .local(name)
    return identity == .ref(head) ? .same : .unverified
  }

  /// `repo` のブランチ。そのリポジトリが手元のいずれかの remote でなければ扱えない。
  private func branchTarget(_ name: String, in repo: GitHubRepoName, pullRequest: Int?)
    -> WorktreeBranchTarget
  {
    switch remotes(of: repo) {
    case .matched(let remotes):
      return .branch(name: name, pullRequest: pullRequest, remotes: remotes)
    case .pending:
      return .pending
    case .none:
      return .unavailable(.noRemote(repo))
    }
  }

  /// `repo` を指す手元の remote（origin を先頭に）。名前は remote の URL から読んだものか、台帳が答えた正式名の
  /// どちらかが等しければよい——URL の名前で決まるのが普通なので、多くの場合は gh を待たない。
  private func remotes(of repo: GitHubRepoName) -> RemoteMatch {
    guard case .read(let remotes) = remoteListing else {
      return remoteListing == nil ? .pending : .none
    }
    let answers = cachedRepositoryNames
    let matched = remotes.compactMap { remote, url -> String? in
      guard let read = GitHubRepoName(remoteURL: url) else { return nil }
      if read == repo { return remote }
      if case .found(let name, _) = answers[read], name == repo { return remote }
      return nil
    }
    if !matched.isEmpty {
      let origin = GitHubRemoteLedger.Resolved.defaultRemote
      return .matched(matched.filter { $0 == origin } + matched.filter { $0 != origin }.sorted())
    }
    guard let probed = probedGitHubState else { return .pending }
    guard probed == .ready, case .pending = remoteLedger else { return .none }
    return .pending
  }
}
