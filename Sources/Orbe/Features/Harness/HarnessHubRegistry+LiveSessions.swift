import Foundation

/// 稼働中の会話が持つ接続・モデル候補の参照。
extension HarnessHubRegistry {
  /// 稼働中の会話で接続済みのセッションが持つモデル候補（親を優先）。
  func liveModelChoice(for kind: HarnessAgentKind) -> HarnessModelChoice? {
    for hub in activeHubs where !hub.closing {
      let sessions = hub.sessionList.filter { $0.kind == kind && $0.process == .ready }
      for session in sessions.sorted(by: { $0.isRoot && !$1.isRoot }) {
        if let choice = session.currentModelChoice, !choice.options.isEmpty { return choice }
      }
    }
    return nil
  }

  /// 稼働中の会話から、指定 CLI の `quota` 対応接続を 1 つ借りる（`.starting` / `.stopping` は対象外）。
  func activeQuotaCapableConnection(for kind: HarnessAgentKind) -> HarnessACPConnection? {
    for hub in activeHubs {
      if let conn = hub.quotaCapableConnection(for: kind) { return conn }
    }
    return nil
  }
}
