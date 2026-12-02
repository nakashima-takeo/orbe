import Foundation

extension WorktreePaletteDataProvider {
  /// Branches の一覧。git の事実・作業ツリーの汚れ（未コミットの変更と未追跡のファイル）の台帳
  /// （`worktreeStatuses`）・開いた時点のタブから組む。掃除の画面（clean）の分類器の入力を組む `rebuild()` と同じ
  /// 台帳を読むので、一覧と掃除の画面は同じ 1 回の取得の件数を出す。PR の要約（どの PR をどのブランチに結び付けるか）
  /// は呼び出し側が決めて渡す。非 git の場所と、git の列挙が着地する前は、列挙が空なので本体の worktree も項目も
  /// 無い一覧になる。
  func branchList(pullRequests: [WorktreeBranchKey: WorktreeBranchPRSummary])
    -> WorktreeBranchList
  {
    WorktreeBranchListBuilder.build(
      WorktreeBranchListBuilder.Input(
        worktrees: facts.worktrees, localBranches: facts.localBranches,
        remoteBranches: facts.remoteBranches, remoteFetchLanded: facts.remoteFetchLanded,
        statuses: landedWorktreeStatuses, tabs: tabs, pullRequests: pullRequests))
  }
}
