import Foundation

/// 対象（Issue・PR・名指しのブランチ）から手元のブランチと用意の仕方を決める材料と、その決め方。事実の層
/// （`WorktreeRepoFacts`）の値をある時点でコピーした値で、タスクにもパレットにも依らない——同じ材料からは、いつ
/// 誰が計算しても同じ答えになる。名前の照合は、組むときに作った集合で引く（全項目を照合しても、ブランチの数との
/// 積にならない）。
struct WorktreeBranchPlanner: Equatable {
  let worktrees: [GitWorktree]
  let localBranches: [GitBranch]
  let remoteBranches: [GitBranch]
  /// 提示時の `fetch --prune` の着地（`WorktreeRepoFacts.remoteFetchLanded`）。
  let remoteFetchLanded: Bool
  /// remote の一覧の読み取り。nil = 未着。
  let remoteListing: WorktreeRepoFacts.RemoteListing?
  /// 設定 `remote.pushDefault`。
  let pushDefaultRemote: String?
  /// gh の可用性。nil = 確認が未完。
  let gitHubState: GitHubAvailability?
  /// remote の URL から読んだ名前 → 正式名の答え。
  let repositoryNames: [GitHubRepoName: GitHubRepositoryResolution]
  /// 新しく作るブランチの名前と作成先の衝突の規則（ブランチ・worktree の一覧と作成先から組む）。
  let newBranchRules: WorktreeNewBranchRules

  private let localNames: Set<String>
  private let remoteNames: Set<String>
  /// ブランチ名 → それを checkout している最初の worktree のパス。
  private let worktreePaths: [String: String]
  private let remoteLedger: GitHubRemoteLedger

  init(
    worktrees: [GitWorktree], localBranches: [GitBranch], remoteBranches: [GitBranch],
    remoteFetchLanded: Bool, remoteListing: WorktreeRepoFacts.RemoteListing?,
    pushDefaultRemote: String?, gitHubState: GitHubAvailability?,
    repositoryNames: [GitHubRepoName: GitHubRepositoryResolution],
    worktreeTemplate: String, repoPath: String
  ) {
    self.worktrees = worktrees
    self.localBranches = localBranches
    self.remoteBranches = remoteBranches
    self.remoteFetchLanded = remoteFetchLanded
    self.remoteListing = remoteListing
    self.pushDefaultRemote = pushDefaultRemote
    self.gitHubState = gitHubState
    self.repositoryNames = repositoryNames
    newBranchRules = WorktreeNewBranchRules(
      localBranches: localBranches.map(\.name), remoteBranches: remoteBranches.map(\.name),
      remoteBranchesLanded: remoteFetchLanded, worktreePaths: worktrees.map(\.path),
      template: worktreeTemplate, repoPath: repoPath)
    localNames = Set(localBranches.map(\.name))
    remoteNames = Set(remoteBranches.map(\.name))
    var paths: [String: String] = [:]
    for worktree in worktrees {
      guard let branch = worktree.branch, paths[branch] == nil else { continue }
      paths[branch] = worktree.path
    }
    worktreePaths = paths
    switch remoteListing {
    case nil: remoteLedger = .pending
    case .unreadable: remoteLedger = GitHubRemoteLedger(remotes: nil, answers: repositoryNames)
    case .read(let remotes):
      remoteLedger = GitHubRemoteLedger(remotes: remotes, answers: repositoryNames)
    }
  }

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

  /// 対象の用意の仕方。
  func plan(for subject: WorktreeBranchSubject) -> WorktreeBranchPlan {
    plan(for: branchTarget(subject))
  }

  /// 対象のブランチ。決まる順は、対象が手元のリポジトリから扱えるか → そのブランチが手元にあるか（無ければ
  /// 提示時の fetch の着地まで決めない）。扱えない理由が重なるときは、head のリポジトリが消えた → remote が無い →
  /// 未決 → 同名のローカルブランチが確かめられない → 手元に無い・作れない、の順に先のものを答える。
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
  func plan(for target: WorktreeBranchTarget) -> WorktreeBranchPlan {
    switch target {
    case .pending:
      return .pending
    case .unavailable(let reason):
      return .unavailable(reason)
    case .branch(let name, let pullRequest, let remotes):
      if let path = worktreePaths[name] { return .open(.directory(path: path)) }
      if localNames.contains(name) { return .open(.localBranch(name: name)) }
      if let remote = remotes.lazy.map({ "\($0)/\(name)" }).first(where: remoteNames.contains) {
        return .open(.remoteBranch(name: remote, existingWorktree: nil))
      }
      guard pullRequest == nil else {
        guard let other = remotes.first(where: { $0 != WorktreeBranchSync.trustedRemote }) else {
          return .unavailable(.notFound(name))
        }
        return .open(.remoteBranch(name: "\(other)/\(name)", existingWorktree: nil))
      }
      guard newBranchRules.allows(name) else { return .unavailable(.cannotCreate(name)) }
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
    if localNames.contains(name) { return true }
    for remote in remotes {
      if remoteNames.contains("\(remote)/\(name)") { return true }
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
      guard case .branch = target, localNames.contains(head.branch) else { return target }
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
    guard let gitHubState else { return .pending }
    guard gitHubState == .ready else { return .unverified }
    guard case .settled(let resolved) = remoteLedger else { return .pending }
    let identity = GitHubBranchIdentities(
      resolved: resolved, localBranches: localBranches.filter { $0.name == name }
    ).local(name)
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
    let matched = remotes.compactMap { remote, url -> String? in
      guard let read = GitHubRepoName(remoteURL: url) else { return nil }
      if read == repo { return remote }
      if case .found(let name, _) = repositoryNames[read], name == repo { return remote }
      return nil
    }
    if !matched.isEmpty {
      let origin = GitHubRemoteLedger.Resolved.defaultRemote
      return .matched(matched.filter { $0 == origin } + matched.filter { $0 != origin }.sorted())
    }
    guard let gitHubState else { return .pending }
    guard gitHubState == .ready, case .pending = remoteLedger else { return .none }
    return .pending
  }
}
