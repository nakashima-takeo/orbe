struct CommitRemovalCheck<Key: Equatable> {
  private var key: Key?
  private var generation = 0

  mutating func begin(_ key: Key) -> Int? {
    guard self.key != key else { return nil }
    self.key = key
    generation &+= 1
    return generation
  }

  func isCurrent(_ token: Int) -> Bool { generation == token }

  mutating func clear() {
    guard key != nil else { return }
    key = nil
    generation &+= 1
  }
}

struct GraphCommitRemovalKey: Equatable {
  let graph: GitCommitGraph
  let head: String?
  let oid: String
}

struct PullRequestCommitRemovalKey: Equatable {
  let state: ObjectIdentifier
  let ends: PullRequestState.DiffEnds
  let oid: String
}
