extension AppState.Operation {
  var macID: Mac.ID {
    switch self {
    case .answer(let request): request.mac
    case .instruct(let tab): tab.mac
    case .start(let workspace): workspace.mac
    case .unregister(let mac): mac
    }
  }

  func mac(in macs: [Mac]) -> String { macs[macID]?.name ?? "Mac" }

  func hasLostTarget(in macs: [Mac]) -> Bool {
    switch self {
    case .answer(let request): macs.hasEnded(request)
    case .instruct(let tab): macs.hasClosed(tab)
    case .start(let workspace): macs.hasRemoved(workspace)
    case .unregister(let mac): macs[mac] == nil
    }
  }
}
