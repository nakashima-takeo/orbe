import Foundation

/// open な Issue・PR の一覧の置き場（タスク画面と共有する `GitHubOpenLists`）の購読と、一覧の元
/// （`WorktreePaletteSource`）の GitHub の部分（`WorktreePaletteGitHub`）の組み立て。置き場の一覧・自分の login が
/// 変わるたびに、データ供給の `rebuild()` を呼ぶ。
extension WorktreePaletteDataProvider {
  /// git の列挙が初めて着地したら、本体の worktree のパスを基点に置き場を開く（リポジトリの解決と一覧 2 本の
  /// 取り直し）。2 回目以降の着地では開き直さない。
  func openOpenLists() {
    guard openListsRoot == nil, facts.hasLandedGit else { return }
    let root = facts.worktreeBase
    openListsRoot = root
    openLists.open(root: root)
    observeOpenLists()
  }

  /// 置き場の、この基点の解決・そのリポジトリの一覧・自分の login が変わったら組み直す。変化 1 回ごとに購読し直す。
  private func observeOpenLists() {
    guard let root = openListsRoot else { return }
    withObservationTracking {
      _ = viewer.login
      if let repo = openLists.roots[root]?.repo { _ = openLists.repositories[repo] }
    } onChange: { [weak self] in
      DispatchQueue.main.async {
        guard let self, self.model != nil else { return }
        self.rebuild()
        self.observeOpenLists()
      }
    }
  }

  /// 一覧の元の GitHub の部分。ブランチの行に重ねる PR は、本体以外の worktree のブランチは掃除の画面が取った
  /// ブランチの PR（`worktreePullRequests`）から、それ以外（本体・未 checkout のローカルブランチ・リモートブランチ）は
  /// 置き場の open な PR から採る——どの行もどちらか一方だけを読むので、同じ行が 2 つの取得元から違う PR を出さない。
  func gitHubSnapshot(
    planner: WorktreeBranchPlanner,
    worktreePullRequests: [WorktreeBranchKey: WorktreeBranchPRSummary]
  ) -> WorktreePaletteGitHub {
    var snapshot = WorktreePaletteGitHub()
    snapshot.login = viewer.login
    snapshot.branchPullRequests = worktreePullRequests
    guard let root = openListsRoot, let entry = openLists.roots[root] else { return snapshot }
    snapshot.resolution = entry.resolution
    snapshot.repo = entry.repo
    guard let repo = entry.repo, let lists = openLists.repositories[repo] else { return snapshot }
    snapshot.issues = Self.byRecentUpdate(lists.issues)
    snapshot.pullRequests = Self.byRecentUpdate(lists.pullRequests)
    snapshot.reviewRequests = lists.reviewRequests
    let pullRequests = snapshot.pullRequests.items ?? []
    snapshot.pullRequestPlans = WorktreePaletteGitHub.pullRequestPlans(
      pullRequests, in: repo, planner: planner)
    let open = openBranchPullRequests(pullRequests, planner: planner)
    snapshot.branchPullRequests.merge(open) { worktree, _ in worktree }
    return snapshot
  }

  private static func byRecentUpdate(_ list: GitHubOpenLists.List) -> GitHubOpenLists.List {
    var sorted = list
    sorted.items = list.items.map(GitHubOpenItem.byRecentUpdate)
    return sorted
  }

  /// 本体・未 checkout のローカルブランチ・リモートブランチごとに、head（リポジトリとブランチ）がそのブランチの
  /// GitHub 上の同一性（`GitHubBranchIdentities`）と等しい open な PR（複数あれば更新の新しい順で先のもの）。
  /// 同一性は PR の行き先と同じ材料（`planner`）の remote の台帳で決まるので、台帳が確定するまでは出さない。
  private func openBranchPullRequests(
    _ pullRequests: [GitHubOpenItem], planner: WorktreeBranchPlanner
  ) -> [WorktreeBranchKey: WorktreeBranchPRSummary] {
    guard case .settled(let resolved) = planner.remoteLedger else { return [:] }
    var byHead: [GitHubBranchRef: Int] = [:]
    for item in pullRequests {
      guard let detail = item.pullRequest, let repo = detail.headRepository else { continue }
      let head = GitHubBranchRef(repo: repo, branch: detail.headRefName)
      if byHead[head] == nil { byHead[head] = item.number }
    }
    guard !byHead.isEmpty else { return [:] }
    let identities = GitHubBranchIdentities(
      resolved: resolved, localBranches: planner.localBranches)
    let worktreeBranches = Set(Self.worktreeBranches(of: planner.worktrees))
    var out: [WorktreeBranchKey: WorktreeBranchPRSummary] = [:]
    func add(_ key: WorktreeBranchKey, _ identity: GitHubBranchIdentity) {
      guard case .ref(let ref) = identity, let number = byHead[ref] else { return }
      out[key] = WorktreeBranchPRSummary(number: number, state: .open)
    }
    for branch in planner.localBranches where !worktreeBranches.contains(branch.name) {
      add(.local(branch.name), identities.local(branch.name))
    }
    for branch in planner.remoteBranches {
      add(.remote(branch.name), identities.remote(branch.name))
    }
    return out
  }
}
