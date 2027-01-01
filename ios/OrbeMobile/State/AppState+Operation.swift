import Foundation

extension AppState {
  struct Stall: Equatable {
    let since: Date?
    let text: String?
    let message: String?
    let isNewHarness: Bool
    let failedAt: Date?

    func applies(to tab: Mac.Tab) -> Bool {
      guard !tab.isDormant else { return false }
      guard isNewHarness else { return since == tab.activity?.changedAt }
      guard !tab.acceptsInstruction, !tab.isHeldByJob else { return false }
      guard let activity = tab.activity else { return since == nil }
      switch activity.state {
      case .working:
        return failedAt.map { activity.changedAt <= $0 } ?? (activity.changedAt == since)
      case .done: return failedAt == nil || activity.changedAt == failedAt
      case .waiting, .idle: return false
      }
    }
  }
}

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
