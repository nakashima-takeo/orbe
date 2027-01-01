import OrbeRemoteWire

extension RemoteState {
  func change(from old: RemoteState) -> RemoteStateChange? {
    guard self != old else { return nil }
    return RemoteStateChange(
      workspaces: .init(from: old.workspaces, to: workspaces),
      tabs: .init(from: old.tabs, to: tabs),
      requests: .init(from: old.requests, to: requests),
      starts: .init(from: old.starts, to: starts))
  }
}

extension RemoteStateChange.Rows {
  fileprivate init(from old: [Row], to new: [Row]) {
    let before = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
    let remaining = Set(new.map(\.id))
    self.init(
      changed: new.filter { before[$0.id] != $0 },
      removed: old.map(\.id).filter { !remaining.contains($0) })
  }
}
