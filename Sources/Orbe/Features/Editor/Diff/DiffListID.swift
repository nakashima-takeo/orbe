enum DiffMode: Hashable {
  case primary
  case commits
}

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

enum DiffListID: Hashable {
  case allChanges
  case section(ScmSection)
  case pullRequestOverview(PullRequestState)
  case commit(oid: String, origin: CommitOrigin)

  var slot: DiffSlot {
    switch self {
    case .allChanges, .section: .changes
    case .pullRequestOverview: .pullRequest
    case .commit(_, let origin): origin.slot
    }
  }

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
