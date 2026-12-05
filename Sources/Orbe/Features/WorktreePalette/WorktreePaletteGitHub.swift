import Foundation

/// 一覧の元の GitHub の部分。open な Issue・PR の一覧の置き場（`GitHubOpenLists`）と「自分」から読んだ値、および
/// その値と決め方の材料から導いた値。
struct WorktreePaletteGitHub: Equatable {
  /// 一覧のリポジトリの解決の状態。
  var resolution: GitHubOpenLists.Resolution = .resolving
  /// 一覧のリポジトリ（解決中・使えない間も、前回解決できたもの）。
  var repo: GitHubRepoName?
  /// Issue の一覧（更新の新しい順）。
  var issues = GitHubOpenLists.List()
  /// PR の一覧（更新の新しい順）。
  var pullRequests = GitHubOpenLists.List()
  /// 自分（所属チームを含む）にレビューを頼んでいる PR の番号。nil = まだ分からない。
  var reviewRequests: Set<Int>?
  /// 自分の login。nil = まだ分からない。
  var login: String?
  /// PR の番号 → 用意の仕方（`WorktreeBranchPlan`）。PR のブランチは作らないので、作成先のディレクトリを確かめずに
  /// 決まる。そのため、一覧の元を組むときに全件で決める。
  var pullRequestPlans: [Int: WorktreeBranchPlan] = [:]
  /// ブランチの行に重ねる PR。
  var branchPullRequests: [WorktreeBranchKey: WorktreeBranchPRSummary] = [:]

  func list(_ kind: GitHubItemKind) -> GitHubOpenLists.List {
    kind == .issue ? issues : pullRequests
  }

  /// `repo` の PR の用意の仕方を、決め方の材料で全件決める（PR の用意の仕方は、ファイルシステムを見ずに手元の値だけで決まる）。
  static func pullRequestPlans(
    _ pullRequests: [GitHubOpenItem], in repo: GitHubRepoName, planner: WorktreeBranchPlanner
  ) -> [Int: WorktreeBranchPlan] {
    var plans: [Int: WorktreeBranchPlan] = [:]
    for item in pullRequests {
      guard let subject = WorktreeBranchSubject(item, in: repo) else { continue }
      plans[item.number] = planner.plan(for: subject)
    }
    return plans
  }
}

/// Issues・PRs の一覧の場所に、行の代わりに出す状態。
enum WorktreePaletteGitHubNote: Equatable {
  /// まだ何も届いていない（スケルトン行）。
  case loading
  /// GitHub の一覧を使えず（gh 不在・未認証・リポジトリが見つからない）、前回の一覧も無い。
  case unavailable(GitHubRepositoryUnavailable)
  /// 取得に失敗し、前回の一覧も無い。
  case failed(GitHubItemKind)
  /// open な項目が 0 件。
  case empty(GitHubItemKind)
  /// 絞り込みのチップに当たる項目が無い。
  case filteredEmpty(GitHubItemKind)
}

/// Issues・PRs の上の、絞り込みのチップの並び。
struct WorktreePaletteChipBar: Equatable {
  /// チップの取得の状態（並びの右に添える）。
  enum Status: Equatable {
    case loading
    /// 前回の一覧を出したまま、解決か取得に失敗した。
    case stale
  }

  struct Chip: Equatable {
    let filter: GitHubItemFilter
    /// 検索で絞った後に、このチップだけで数えた件数。自分の login・レビュー依頼が分からなければ nil。
    let count: Int?
    let isOn: Bool
  }

  let kind: GitHubItemKind
  let chips: [Chip]
  /// 一覧のリポジトリ名（owner を除く）。
  let repository: String?
  let status: Status?
}
