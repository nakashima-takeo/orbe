import Foundation

extension HarnessHubRegistry {
  func liveModelChoice(for kind: HarnessAgentKind) -> HarnessModelChoice? {
    for hub in activeHubs where !hub.closing {
      let sessions = hub.sessionList.filter { $0.kind == kind && $0.process == .ready }
      for session in sessions.sorted(by: { $0.isRoot && !$1.isRoot }) {
        if let choice = session.currentModelChoice, !choice.options.isEmpty { return choice }
      }
    }
    return nil
  }

  func activeQuotaCapableConnection(for kind: HarnessAgentKind) -> HarnessACPConnection? {
    for hub in activeHubs {
      if let conn = hub.quotaCapableConnection(for: kind) { return conn }
    }
    return nil
  }
}
