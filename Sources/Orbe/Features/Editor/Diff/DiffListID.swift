/// 画面内の本体表示モード（変更タブ／変更ファイルタブ側か、グラフタブ／コミットタブ側か）。
enum DiffMode: Hashable {
  /// Changes: 変更タブ / PR: 変更ファイルタブ。
  case primary
  /// Changes: グラフタブ / PR: コミットタブ。
  case commits
}

/// セッションが保持する差分のスロット（画面とモードの組ごとに独立して一覧と個別を持つ）。
enum DiffSlot: Hashable, CaseIterable {
  case changes
  case changesCommit
  case pullRequest
  case pullRequestCommit

  var screen: EditorScreen {
    switch self {
    case .changes, .changesCommit: .changes
    case .pullRequest, .pullRequestCommit: .pullRequest
    }
  }

  var mode: DiffMode {
    switch self {
    case .changes, .pullRequest: .primary
    case .changesCommit, .pullRequestCommit: .commits
    }
  }
}

/// 本体に出す一覧の識別。
enum DiffListID: Hashable {
  /// ソース管理のすべての変更の一覧。
  case allChanges
  /// ソース管理の区分の一覧。
  case section(ScmSection)
  /// PR の概要と全変更ファイルの一覧。
  case pullRequestOverview(PullRequestState)
  /// コミットの概要と全変更ファイルの一覧。
  case commit(oid: String, origin: CommitOrigin)

  /// 一覧を保持するスロット。
  var slot: DiffSlot {
    switch self {
    case .allChanges, .section: .changes
    case .pullRequestOverview: .pullRequest
    case .commit(_, let origin): origin.slot
    }
  }

  /// 一覧を出す画面。
  var screen: EditorScreen { slot.screen }

  static func == (lhs: Self, rhs: Self) -> Bool {
    switch (lhs, rhs) {
    case (.allChanges, .allChanges): true
    case (.section(let a), .section(let b)): a == b
    case (.pullRequestOverview(let a), .pullRequestOverview(let b)): a === b
    case (.commit(let oidA, let originA), .commit(let oidB, let originB)):
      oidA == oidB && originA == originB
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
    case .commit(let oid, let origin):
      hasher.combine(3)
      hasher.combine(oid)
      hasher.combine(origin)
    }
  }
}
