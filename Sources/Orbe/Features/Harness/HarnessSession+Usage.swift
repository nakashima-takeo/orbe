import Foundation

/// ACP `usage_update`・`quota/status_update` のセッション側の反映と、プラン使用量ストアへの通知。
extension HarnessSession {
  /// `used`・`size` の更新で `cost` が省略されたときは直前の累積コストを保持する（ターン途中の更新はコストを含まない）。
  func applyUsageUpdate(_ update: HarnessACPUsageUpdate, host: HarnessSessionHost) {
    let nextCost =
      update.cost.map { HarnessContextCost(amount: $0.amount, currency: $0.currency) }
      ?? contextUsage?.cost
    let next: HarnessContextUsage?
    if let used = update.used, let size = update.size {
      next = HarnessContextUsage(usedTokens: used, contextWindowSize: size, cost: nextCost)
    } else if let current = contextUsage, update.cost != nil {
      next = HarnessContextUsage(
        usedTokens: current.usedTokens, contextWindowSize: current.contextWindowSize, cost: nextCost
      )
    } else {
      next = contextUsage
    }
    if next != contextUsage {
      contextUsage = next
      host.onSessionContextUsageChanged(self)
    }
    if let rateLimit = update.claudeRateLimit, kind == .claude {
      host.onSessionUsageSignal(.claudeRateLimitReceived(rateLimit))
    }
  }

  func handleQuotaStatusUpdate(_ status: HarnessACPQuotaStatus, token: UInt64) {
    guard isActiveConnection(token: token), let host, !host.isClosing else { return }
    host.onSessionUsageSignal(.quotaStatusUpdated(kind: kind, status: status))
  }

  /// 接続確立時に、ハンドシェイク中に受信済みの使用量を反映し、子セッションの `quota` 対応接続を通知する。
  /// 親セッションの接続通知は、会話レジストリが `.active` への昇格を確定した後に `HarnessHub` が行う。
  func publishConnectedQuota(_ conn: HarnessACPConnection, host: HarnessSessionHost) {
    if let latest = conn.latestQuotaStatus {
      host.onSessionUsageSignal(.quotaStatusUpdated(kind: kind, status: latest))
    }
    if !isRoot, conn.info.supportsQuota {
      host.onSessionUsageSignal(.quotaCapableSessionConnected(kind: kind))
    }
  }
}
