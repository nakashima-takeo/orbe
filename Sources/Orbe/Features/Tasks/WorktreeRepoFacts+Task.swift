import Foundation

/// タスクの行き先の決定。主の結び付きは、タスクに結び付いた先頭の Issue・PR。タスクだけが知る規則（タスクの worktree
/// が今あればそれ、主の PR の head は `GitHubItemCache` から引く）を足し、Issue・PR・ブランチ名から手元のブランチを決める規則は事実の層（`branchTarget`）に任せる。
/// ⌘T の先頭の欄と `start_task` が同じ規則を通る。
extension WorktreeRepoFacts {
  /// 先頭の欄の行き先。決まる順は、タスクの文脈があるか → タスクの worktree が今の一覧にあるか → 主の結び付きの Issue・PR の
  /// ブランチ。
  func taskTarget(_ inputs: TaskWorktreeInputs) -> TaskWorktreeTarget {
    guard inputs.taskID != nil, repo != nil else { return .none }
    if let worktree = inputs.worktree,
      let match = worktrees.first(where: {
        GitWorktreeRoot.normalizedPath($0.path) == worktree.path
      })
    {
      return .worktree(path: match.path)
    }
    guard let primary = inputs.primary else { return .none }
    switch (primary.kind, inputs.pullRequestHead) {
    case (.issue, _):
      return .branch(branchTarget(.issue(primary.item)))
    case (.pr, .found(let head)):
      return .branch(branchTarget(.pullRequest(number: primary.item.number, head: head)))
    case (.pr, .pending):
      return .branch(.pending)
    case (.pr, .none), (.pr, .unavailable):
      return .branch(.unavailable(.headRepositoryGone))
    }
  }

  /// 渡されたブランチ名の行き先。主の結び付きのリポジトリ（無ければ origin のリポジトリ）のブランチとして探す。
  /// 探す順は Issue のブランチと同じく、新しいブランチの push 先の remote → そのリポジトリを指す remote。
  func taskTarget(branch name: String, primary: GitHubRepoName?) -> TaskWorktreeTarget {
    guard repo != nil else { return .none }
    return .branch(branchTarget(.named(name, in: primary)))
  }
}
