import Foundation

extension AppState {
  enum Operation: Hashable {
    case answer(RequestRef)
    case instruct(TabRef)
    case start(WorkspaceRef)
    case unregister(Mac.ID)
  }

  enum Progress: Equatable {
    case sending(Choice.ID? = nil)
    case failed(Failure, since: Date? = nil)
    case accepted
    case notStarted(Stall)

    var isSending: Bool { if case .sending = self { true } else { false } }
  }

  struct Stall: Equatable {
    let since: Date?
    let text: String?
    let message: String?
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
