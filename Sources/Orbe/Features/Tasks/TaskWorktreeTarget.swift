import Foundation

/// 先頭の「#221 の worktree」の欄を決めるのに要る、⌘T の外（タスクのストア・GitHub の値の置き場）の値の写し。
/// モデルが描くたびにストアと置き場から導き、カードがその変化を見て provider に組み直させる（provider に
/// 届く経路はこの 1 本）。
struct TaskWorktreeInputs: Equatable {
  /// 主の PR の head（ブランチ名を GitHub から取る）。
  enum PullRequestHead: Equatable {
    /// 主が PR でない。
    case none
    /// まだ取れていない（試していないか、取得中）。
    case pending
    /// 取れなかった・head のリポジトリが消えている。
    case unavailable
    case found(GitHubBranchRef)
  }

  /// 文脈のタスク。文脈が無い・タスクが消えたなら nil。
  let taskID: Int?
  let worktree: TaskWorktree?
  let primary: TaskLink?
  let pullRequestHead: PullRequestHead

  static let none = TaskWorktreeInputs(
    taskID: nil, worktree: nil, primary: nil, pullRequestHead: .none)
}

extension TaskWorktreeInputs {
  /// タスクと置き場から導く。
  init(task: TaskItem?, items: GitHubItemCache) {
    guard let task else {
      self = .none
      return
    }
    let primary = task.links.first
    var head = PullRequestHead.none
    if let primary, primary.kind == .pr {
      switch items.answers[primary.item] {
      case .found(let summary):
        head = summary.pullRequest?.head.map(PullRequestHead.found) ?? .unavailable
      case .missing:
        head = .unavailable
      case nil:
        head = items.isAwaitingAnswer(primary.item) ? .pending : .unavailable
      }
    }
    self.init(taskID: task.id, worktree: task.worktree, primary: primary, pullRequestHead: head)
  }
}

/// タスクの行き先（⌘T の先頭の欄・`start_task`）。リポジトリの事実の層の事実と、文脈の入力から導く（`taskTarget`）。
enum TaskWorktreeTarget: Equatable {
  /// 文脈が無い・主の結び付きが無い・git の外のとき。
  case none
  /// タスクの worktree（今の一覧にある worktree のパス）。
  case worktree(path: String)
  /// 主の結び付き（Issue なら `issue/<N>`、PR ならその head）か、渡されたブランチ名から決まるブランチ。
  case branch(WorktreeBranchTarget)

  /// 用意の仕方。タスクの worktree はそのディレクトリを開き、ブランチは事実の層の規則（`WorktreeRepoFacts.plan`）で
  /// 決める。文脈が無ければ nil。
  func plan(
    worktrees: [GitWorktree], localBranches: [GitBranch], remoteBranches: [GitBranch],
    newBranchRules: WorktreeNewBranchRules?
  ) -> WorktreeBranchPlan? {
    switch self {
    case .none:
      nil
    case .worktree(let path):
      .open(.directory(path: path))
    case .branch(let target):
      WorktreeRepoFacts.plan(
        for: target, worktrees: worktrees, localBranches: localBranches,
        remoteBranches: remoteBranches, newBranchRules: newBranchRules)
    }
  }
}
