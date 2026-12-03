import Foundation

/// Branches の一覧。本体は並びの外の別格で、残りの worktree とブランチは段の順に並ぶ。
struct WorktreeBranchList: Equatable {
  /// 本体（`GitWorktree.isMain`）。列挙に本体が無ければ nil。
  var main: WorktreeBranchMain?
  /// タブの占有なしの worktree → 未 checkout のブランチ → タブの占有ありの worktree の順。
  var items: [WorktreeBranchItem] = []

  /// 行に PR を重ねた一覧。一覧は git の事実だけで組み、GitHub から届く PR は後から重ねる——PR の到着で git の
  /// 事実が変わったように見せない。
  func overlaying(_ pullRequests: [WorktreeBranchKey: WorktreeBranchPRSummary]) -> Self {
    guard !pullRequests.isEmpty else { return self }
    var list = self
    if let branch = main?.branch { list.main?.pullRequest = pullRequests[.local(branch)] }
    for index in list.items.indices {
      list.items[index].pullRequest = list.items[index].key.flatMap { pullRequests[$0] }
    }
    return list
  }
}

/// 一覧の本体。
struct WorktreeBranchMain: Equatable {
  let path: String
  /// checkout しているブランチ。detached なら nil。
  let branch: String?
  /// 作業ツリーの汚れ（未コミットの変更と未追跡のファイル）の件数。取得の着地前・確かめられなかったときは nil。
  let status: GitWorktreeStatusCounts?
  /// upstream との差（origin を追跡するローカルブランチで、パレットを開いたときの fetch の着地後だけ）。
  let sync: WorktreeBranchSync?
  var pullRequest: WorktreeBranchPRSummary?
  /// ここに割り当たったタブ（タブの順）。
  let tabs: [WorktreeTabSnapshot]
  /// タブの状態を 1 つに集約した種別。
  let agentStateKind: AgentStateIcon.Kind?
  /// アクティブなタブが居る。
  let isCurrent: Bool
}

/// 一覧の 1 項目（本体以外の worktree、または未 checkout のブランチ）。
struct WorktreeBranchItem: Equatable {
  /// 段。タブの割り当ては、掃除の画面（clean）が「使用中」を決めるのと同じ規則（`WorktreeTabAssignment`）。
  enum Tier: Equatable {
    /// タブが 1 枚も割り当たらない worktree。
    case unoccupied
    /// どの worktree でも checkout されていないブランチ（ローカルの後にリモート）。
    case notCheckedOut
    /// タブが 1 枚以上割り当たる worktree（復元待ちのタブだけでもここ。掃除の画面の「使用中」と一致する）。
    case occupied
  }

  let tier: Tier
  /// ブランチ名（リモートは `origin/x`）。detached の worktree はディレクトリ名。
  let name: String
  /// worktree のパス。未 checkout のブランチは nil。
  let path: String?
  /// 相対日時（ローカルブランチの列挙の値。リモートは `author · 相対日時`）。detached の worktree は nil。
  let relativeDate: String?
  /// 作業ツリーの汚れの件数。worktree でない・取得の着地前・確かめられなかったときは nil。
  let status: GitWorktreeStatusCounts?
  /// upstream との差（origin を追跡するローカルブランチで、パレットを開いたときの fetch の着地後だけ）。
  let sync: WorktreeBranchSync?
  var pullRequest: WorktreeBranchPRSummary?
  /// ここに割り当たったタブ（タブの順）。
  let tabs: [WorktreeTabSnapshot]
  /// タブの状態を 1 つに集約した種別。
  let agentStateKind: AgentStateIcon.Kind?
  /// アクティブなタブが居る。
  let isCurrent: Bool
  /// ↵ で開く行き先。
  let destination: WorktreeDestination
  /// PR を引くキー（種別つきのブランチ名）。detached の worktree は nil。
  let key: WorktreeBranchKey?
}

/// PR の要約を引くキー（種別つきのブランチ名）。
enum WorktreeBranchKey: Hashable {
  /// ローカルブランチ名（`feat/x`）。
  case local(String)
  /// リモートブランチ名（`origin/feat/x`）。
  case remote(String)
}

/// ブランチに結び付いた PR の要約。どの PR をどのブランチに結び付けるかは呼び出し側が決める。
struct WorktreeBranchPRSummary: Equatable {
  enum State: Equatable {
    case open, merged, closed
  }

  let number: Int
  let state: State
}

extension WorktreeBranchPRSummary {
  /// 行が語る PR（open があればそれ、無ければ open でない最新）。PR が無ければ nil。
  init?(_ pullRequests: WorktreeBranchPullRequests) {
    guard let pullRequest = pullRequests.open ?? pullRequests.settled else { return nil }
    number = pullRequest.number
    switch pullRequest.state {
    case "OPEN": state = .open
    case "MERGED": state = .merged
    default: state = .closed
    }
  }
}

/// 1 本のブランチの PR（gh の並び＝作成日時の降順）から、掃除の分類と Branches の一覧が読む PR を選ぶ。両方が
/// この 1 つを通るので、同じ worktree の行が掃除と一覧で別の PR を指さない。
struct WorktreeBranchPullRequests {
  /// 最初の open の PR。
  let open: GitHubBranchPR?
  /// 最初の open でない PR（merged か closed）。
  let settled: GitHubBranchPR?

  init(_ pullRequests: [GitHubBranchPR]) {
    open = pullRequests.first { $0.state == "OPEN" }
    settled = pullRequests.first { $0.state != "OPEN" }
  }
}
