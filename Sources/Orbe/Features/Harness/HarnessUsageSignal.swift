import Foundation

struct HarnessAgyManualRetry: Equatable, Sendable {
  struct PoolLimit: Equatable, Sendable {
    let poolId: String
    let family: String?
    let serials: [HarnessQuotaPool.Meter: UInt64]

    init(
      poolId: String,
      family: String? = nil,
      serials: [HarnessQuotaPool.Meter: UInt64]
    ) {
      self.poolId = poolId
      self.family = family ?? HarnessQuotaPool.agyFamily(id: poolId)
      self.serials = serials
    }

    init?(pool: HarnessQuotaPool, threshold: HarnessFallbackThreshold = .limitOnly) {
      let serials = pool.agyWindows.compactMapValues { window in
        window.reaches(threshold: threshold) ? window.manualRetrySerial : nil
      }
      guard !serials.isEmpty else { return nil }
      poolId = pool.id
      family = pool.agyFamily
      self.serials = serials
    }

    func matches(_ other: Self) -> Bool {
      serials == other.serials
        && (poolId == other.poolId || (family != nil && family == other.family))
    }

    func matchesPool(_ pool: HarnessQuotaPool) -> Bool {
      pool.id == poolId || (family != nil && pool.agyFamily == family)
    }
  }

  struct Limit: Equatable, Sendable {
    let pools: [PoolLimit]

    init?(pools: [PoolLimit]) {
      guard !pools.isEmpty else { return nil }
      self.pools = pools
    }

    init(
      poolId: String,
      family: String? = nil,
      serials: [HarnessQuotaPool.Meter: UInt64]
    ) {
      pools = [PoolLimit(poolId: poolId, family: family, serials: serials)]
    }

    var family: String? {
      let families = Set(pools.compactMap(\.family))
      return families.count == 1 && pools.allSatisfy({ $0.family != nil }) ? families.first : nil
    }

    func matches(_ other: Self) -> Bool {
      guard pools.count == other.pools.count else { return false }
      var remaining = other.pools
      for entry in pools {
        guard let index = remaining.firstIndex(where: { entry.matches($0) }) else {
          return false
        }
        remaining.remove(at: index)
      }
      return true
    }
  }

  let adapter: HarnessAdapterCommand
  let model: String?
  let limit: Limit

  func matches(_ completed: String?) -> Bool {
    if model == completed { return true }
    let limitFamily = HarnessCLIQuota.agyFamily(for: model) ?? limit.family
    if model == nil, limitFamily == nil { return true }
    guard let limitFamily else { return false }
    let completedFamily =
      HarnessCLIQuota.agyFamily(for: completed) ?? (model == nil ? "gemini" : nil)
    return completedFamily == limitFamily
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
