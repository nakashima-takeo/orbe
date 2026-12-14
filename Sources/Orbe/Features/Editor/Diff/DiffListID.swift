/// 本体に出す一覧の識別。
enum DiffListID: Hashable {
  /// ソース管理のすべての変更の一覧。
  case allChanges
  /// ソース管理の区分の一覧。
  case section(ScmSection)
  /// PR の概要と全変更ファイルの一覧。
  case pullRequestOverview(PullRequestState)

  /// 一覧を出す画面。
  var screen: EditorScreen {
    switch self {
    case .allChanges, .section: .changes
    case .pullRequestOverview: .pullRequest
    }
  }

  static func == (lhs: Self, rhs: Self) -> Bool {
    switch (lhs, rhs) {
    case (.allChanges, .allChanges): true
    case (.section(let a), .section(let b)): a == b
    case (.pullRequestOverview(let a), .pullRequestOverview(let b)): a === b
    default: false
    }
  }

  func hash(into hasher: inout Hasher) {
    switch self {
    case .allChanges:
      hasher.combine(0)
    case .section(let section):
      hasher.combine(1)
      hasher.combine(section)
    case .pullRequestOverview(let state):
      hasher.combine(2)
      hasher.combine(ObjectIdentifier(state))
    }
  }
}
