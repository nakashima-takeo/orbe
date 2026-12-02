import Foundation

/// git の列挙・作業ツリーの汚れ（未コミットの変更と未追跡のファイル）の件数・タブ・PR の要約から Branches の
/// 一覧を組み立てる純粋関数（subprocess 非依存）。
/// 入力を組むのはデータプロバイダ（`branchList(pullRequests:)`）の 1 箇所。
enum WorktreeBranchListBuilder {
  struct Input {
    var worktrees: [GitWorktree] = []
    /// 新しい順（列挙の順）。段の中の並びはこの順に従う。
    var localBranches: [GitBranch] = []
    var remoteBranches: [GitBranch] = []
    /// パレットを開いたときの `fetch --prune` が着地した。upstream との差は着地後の値だけを出す——fetch 前の差は古い remote
    /// 追跡 ref との差で、事実と異なる。
    var remoteFetchLanded = false
    /// 作業ツリーの汚れの件数（取得が着地した path だけ）。
    var statuses: [String: GitWorktreeStatusCounts] = [:]
    var tabs: [WorktreeTabSnapshot] = []
    var pullRequests: [WorktreeBranchKey: WorktreeBranchPRSummary] = [:]
  }

  static func build(_ input: Input) -> WorktreeBranchList {
    let assigned = WorktreeTabAssignment.assign(
      input.tabs, cwd: \.cwd, to: input.worktrees.map(\.path))
    let branchByName = Dictionary(
      input.localBranches.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
    let sync = { (name: String?) -> WorktreePaletteBranchSync? in
      guard input.remoteFetchLanded, let branch = name.flatMap({ branchByName[$0] }) else {
        return nil
      }
      return WorktreePaletteBranchSync(branch)
    }
    let main = input.worktrees.first(where: \.isMain).map { worktree in
      let tabs = assigned[worktree.path] ?? []
      return WorktreeBranchMain(
        path: worktree.path, branch: worktree.branch, status: input.statuses[worktree.path],
        sync: sync(worktree.branch),
        pullRequest: worktree.branch.flatMap { input.pullRequests[.local($0)] }, tabs: tabs,
        agentStateKind: foldedKind(tabs), isCurrent: tabs.contains(where: \.isActive))
    }
    // 実体の無い worktree は開く先が無いので項目にしない（片付けるのは掃除の画面）。そのブランチは checkout 中の
    // ままなので、未 checkout の段にも出ない。
    let worktrees = ordered(
      input.worktrees.filter { !$0.isMain && !$0.isPrunable }, by: input.localBranches)
    let worktreeItems = worktrees.map { worktree in
      let tabs = assigned[worktree.path] ?? []
      return WorktreeBranchItem(
        tier: tabs.isEmpty ? .unoccupied : .occupied,
        name: worktree.branch ?? (worktree.path as NSString).lastPathComponent,
        path: worktree.path,
        relativeDate: worktree.branch.flatMap { branchByName[$0]?.relativeDate },
        status: input.statuses[worktree.path], sync: sync(worktree.branch),
        pullRequest: worktree.branch.flatMap { input.pullRequests[.local($0)] }, tabs: tabs,
        agentStateKind: foldedKind(tabs), isCurrent: tabs.contains(where: \.isActive),
        destination: .directory(path: worktree.path))
    }
    return WorktreeBranchList(
      main: main,
      items: worktreeItems.filter { $0.tier == .unoccupied } + branchItems(input, sync: sync)
        + worktreeItems.filter { $0.tier == .occupied })
  }

  /// 未 checkout のブランチ。どの worktree でも checkout されていないローカルブランチの後に、同名のローカル
  /// ブランチが無いリモートブランチ。どちらも列挙の順。
  private static func branchItems(
    _ input: Input, sync: (String?) -> WorktreePaletteBranchSync?
  ) -> [WorktreeBranchItem] {
    let checkedOut = Set(input.worktrees.compactMap(\.branch))
    let local = input.localBranches.filter { !checkedOut.contains($0.name) }.map { branch in
      WorktreeBranchItem(
        tier: .notCheckedOut, name: branch.name, path: nil, relativeDate: branch.relativeDate,
        status: nil, sync: sync(branch.name), pullRequest: input.pullRequests[.local(branch.name)],
        tabs: [], agentStateKind: nil, isCurrent: false,
        destination: .localBranch(name: branch.name))
    }
    let localNames = Set(input.localBranches.map(\.name))
    let remote = input.remoteBranches.compactMap { branch -> WorktreeBranchItem? in
      let localName = GitBranch.localName(fromRemote: branch.name)
      guard !localNames.contains(localName) else { return nil }
      return WorktreeBranchItem(
        tier: .notCheckedOut, name: branch.name, path: nil, relativeDate: branch.relativeDate,
        status: nil, sync: nil, pullRequest: input.pullRequests[.remote(branch.name)], tabs: [],
        agentStateKind: nil, isCurrent: false,
        destination: .remoteBranch(
          name: branch.name,
          existingWorktree: input.worktrees.first { $0.branch == localName }?.path))
    }
    return local + remote
  }

  /// ブランチの新しい順（ローカルブランチの列挙順）。detached の worktree は末尾に列挙の順で置く。
  private static func ordered(_ worktrees: [GitWorktree], by localBranches: [GitBranch])
    -> [GitWorktree]
  {
    var rank: [String: Int] = [:]
    for (index, branch) in localBranches.enumerated() where rank[branch.name] == nil {
      rank[branch.name] = index
    }
    let detached = localBranches.count + 1
    return worktrees.enumerated().sorted { lhs, rhs in
      let left = lhs.element.branch.map { rank[$0] ?? localBranches.count } ?? detached
      let right = rhs.element.branch.map { rank[$0] ?? localBranches.count } ?? detached
      return (left, lhs.offset) < (right, rhs.offset)
    }.map(\.element)
  }

  private static func foldedKind(_ tabs: [WorktreeTabSnapshot]) -> AgentStateIcon.Kind? {
    WorktreeTabAssignment.foremost(tabs, state: \.agentState)?.agentStateKind
  }
}
