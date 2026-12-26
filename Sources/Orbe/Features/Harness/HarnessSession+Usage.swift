import Foundation

extension HarnessSession {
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
    guard isActiveConnection(token: token), connection != nil, process == .ready,
      let host, !host.isClosing
    else { return }
    host.onSessionUsageSignal(.quotaStatusUpdated(kind: kind, status: status))
  }

  func publishConnectedQuota(_ conn: HarnessACPConnection, host: HarnessSessionHost) {
    if let latest = conn.latestQuotaStatus {
      host.onSessionUsageSignal(.quotaStatusUpdated(kind: kind, status: latest))
    }
    if !isRoot, conn.info.supportsQuota {
      host.onSessionUsageSignal(.quotaCapableSessionConnected(kind: kind))
    }
  }
}
