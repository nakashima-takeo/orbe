import OrbeRemoteWire

extension RemoteState {
  func applying(_ change: RemoteStateChange) -> RemoteState {
    RemoteState(
      workspaces: change.workspaces.applied(to: workspaces), tabs: change.tabs.applied(to: tabs),
      requests: change.requests.applied(to: requests), starts: change.starts.applied(to: starts)
    ).inOrder
  }

  var inOrder: RemoteState {
    let places = Dictionary(workspaces.map { ($0.id, $0.order) }, uniquingKeysWith: min)
    func place(_ tab: Tab) -> (Int, Int) { (places[tab.workspaceId] ?? .max, tab.order) }
    return RemoteState(
      workspaces: workspaces.sorted { $0.order < $1.order },
      tabs: tabs.sorted { place($0) < place($1) },
      requests: requests.sorted {
        ($0.raisedAt.milliseconds, $0.id) < ($1.raisedAt.milliseconds, $1.id)
      },
      starts: starts.sorted {
        ($0.startedAt.milliseconds, $0.id.uuidString)
          < ($1.startedAt.milliseconds, $1.id.uuidString)
      })
  }
}

extension RemoteStateChange.Rows {
  fileprivate func applied(to rows: [Row]) -> [Row] {
    let replaced = Set(removed).union(changed.map(\.id))
    return rows.filter { !replaced.contains($0.id) } + changed
  }
}
