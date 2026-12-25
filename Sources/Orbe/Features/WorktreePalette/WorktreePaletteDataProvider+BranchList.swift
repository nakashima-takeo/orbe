import Foundation

extension WorktreePaletteDataProvider {
  func branchList() -> WorktreeBranchList {
    WorktreeBranchListBuilder.build(
      WorktreeBranchListBuilder.Input(
        worktrees: facts.worktrees, localBranches: facts.localBranches,
        remoteBranches: facts.remoteBranches, remoteFetchLanded: facts.remoteFetchLanded,
        statuses: landedWorktreeStatuses, tabs: usage.tabs))
  }
}
