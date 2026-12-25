import Foundation

enum WorktreeBranchListBuilder {
  struct Input {
    var worktrees: [GitWorktree] = []
    var localBranches: [GitBranch] = []
    var remoteBranches: [GitBranch] = []
    var remoteFetchLanded = false
    var statuses: [String: GitWorktreeStatusCounts] = [:]
    var tabs: [WorktreeTabSnapshot] = []
  }

  static func build(_ input: Input) -> WorktreeBranchList {
    let assigned = WorktreeTabAssignment.assign(
      input.tabs, cwd: \.cwd, to: input.worktrees.map(\.path))
    let branchByName = Dictionary(
      input.localBranches.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
    let sync = { (name: String?) -> WorktreeBranchSync? in
      guard input.remoteFetchLanded, let branch = name.flatMap({ branchByName[$0] }) else {
        return nil
      }
      return WorktreeBranchSync(branch)
    }
    let main = input.worktrees.first(where: \.isMain).map { worktree in
      let tabs = assigned[worktree.path] ?? []
      return WorktreeBranchMain(
        path: worktree.path, branch: worktree.branch, status: input.statuses[worktree.path],
        sync: sync(worktree.branch), pullRequest: nil, tabs: tabs,
        agentStateKind: foldedKind(tabs), isCurrent: tabs.contains(where: \.isActive))
    }
    let worktrees = ordered(
      input.worktrees.filter { !$0.isMain && !$0.isPrunable }, by: input.localBranches)
    let worktreeItems = worktrees.map { worktree in
      let tabs = assigned[worktree.path] ?? []
      return WorktreeBranchItem(
        tier: tabs.isEmpty ? .unoccupied : .occupied,
        name: worktree.branch ?? (worktree.path as NSString).lastPathComponent,
        path: worktree.path,
        relativeDate: worktree.branch.flatMap { branchByName[$0]?.relativeDate },
        status: input.statuses[worktree.path], sync: sync(worktree.branch), pullRequest: nil,
        tabs: tabs, agentStateKind: foldedKind(tabs), isCurrent: tabs.contains(where: \.isActive),
        destination: .directory(path: worktree.path),
        key: worktree.branch.map(WorktreeBranchKey.local))
    }
    return WorktreeBranchList(
      main: main,
      items: worktreeItems.filter { $0.tier == .unoccupied } + branchItems(input, sync: sync)
        + worktreeItems.filter { $0.tier == .occupied })
  }

  private static func branchItems(
    _ input: Input, sync: (String?) -> WorktreeBranchSync?
  ) -> [WorktreeBranchItem] {
    let checkedOut = Set(input.worktrees.compactMap(\.branch))
    let local = input.localBranches.filter { !checkedOut.contains($0.name) }.map { branch in
      WorktreeBranchItem(
        tier: .notCheckedOut, name: branch.name, path: nil, relativeDate: branch.relativeDate,
        status: nil, sync: sync(branch.name), pullRequest: nil, tabs: [], agentStateKind: nil,
        isCurrent: false, destination: .localBranch(name: branch.name), key: .local(branch.name))
    }
    let localNames = Set(input.localBranches.map(\.name))
    let remote = input.remoteBranches.compactMap { branch -> WorktreeBranchItem? in
      let localName = GitBranch.localName(fromRemote: branch.name)
      guard !localNames.contains(localName) else { return nil }
      return WorktreeBranchItem(
        tier: .notCheckedOut, name: branch.name, path: nil, relativeDate: branch.relativeDate,
        status: nil, sync: nil, pullRequest: nil, tabs: [], agentStateKind: nil, isCurrent: false,
        destination: .remoteBranch(
          name: branch.name,
          existingWorktree: input.worktrees.first { $0.branch == localName }?.path),
        key: .remote(branch.name))
    }
    return local + remote
  }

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
