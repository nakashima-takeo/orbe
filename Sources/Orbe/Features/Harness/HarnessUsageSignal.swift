import Foundation

struct HarnessAgyManualRetry: Equatable, Sendable {
  struct Limit: Equatable, Sendable {
    let poolId: String
    let serials: [HarnessQuotaPool.Meter: UInt64]
  }

  let adapter: HarnessAdapterCommand
  let model: String?
  let limit: Limit

  func matches(_ completed: String?) -> Bool {
    if model == completed { return true }
    let completedFamily =
      HarnessCLIQuota.agyFamily(for: completed) ?? (model == nil ? "gemini" : nil)
    guard let completedFamily else { return false }
    return completedFamily
      == (HarnessCLIQuota.agyFamily(for: model) ?? HarnessQuotaPool.agyFamily(id: limit.poolId))
  }
}

enum HarnessUsageSignal: Equatable, Sendable {
  case agyRetrySucceeded(HarnessAgyManualRetry)
  case quotaStatusUpdated(
    kind: HarnessAgentKind, status: HarnessACPQuotaStatus,
    agyAdapterCommand: HarnessAdapterCommand? = nil)
  case claudeRateLimitReceived(HarnessACPClaudeRateLimit)
  case quotaCapableSessionConnected(kind: HarnessAgentKind)
  case turnCompleted(
    kind: HarnessAgentKind, isRoot: Bool, agyAdapterCommand: HarnessAdapterCommand? = nil)
  case quotaExceeded(
    kind: HarnessAgentKind,
    model: String?,
    sessionModelHints: HarnessQuotaModelHints?,
    detail: HarnessTurnQuotaExceeded, agyAdapterCommand: HarnessAdapterCommand? = nil)
}

enum HarnessUsageFetchOutcome: Equatable, Sendable {
  case loaded(pools: [HarnessQuotaPool], overage: HarnessOverageQuota?)
  case unavailable
  case notQueried
  case failed
}
