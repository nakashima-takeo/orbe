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

    func isCovered(by permitted: Self) -> Bool {
      !serials.isEmpty
        && serials.allSatisfy { permitted.serials[$0.key] == $0.value }
        && (poolId == permitted.poolId || (family != nil && family == permitted.family))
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

    func isCovered(by permitted: Self) -> Bool {
      guard !pools.isEmpty else { return false }
      var remaining = permitted.pools
      for entry in pools {
        guard let index = remaining.firstIndex(where: { entry.isCovered(by: $0) }) else {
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
    let isDefaultLaunch = HarnessCLIQuota.isAgyDefaultModel(model)
    let limitFamily = HarnessCLIQuota.agyFamily(for: model) ?? limit.family
    if isDefaultLaunch, limitFamily == nil { return true }
    guard let limitFamily else { return false }
    let completedFamily =
      HarnessCLIQuota.agyTargetFamily(for: completed) ?? (isDefaultLaunch ? "gemini" : nil)
    return completedFamily == limitFamily
  }

  func allowedClearPoolIds(
    in quota: HarnessCLIQuota, completedModel: String?
  ) -> Set<String> {
    if HarnessCLIQuota.isAgyDefaultModel(completedModel) {
      let applied = quota.applicablePools(forModel: completedModel, hints: .empty, at: nil)
      if !quota.isPartial, applied.count == 1 {
        return Set(applied.map(\.id))
      }
      return Set(applied.filter { $0.isAgySharedFamilyPool(family: "gemini") }.map(\.id))
    }
    let applied = quota.applicablePools(forModel: completedModel, hints: .empty, at: nil)
    if !applied.isEmpty {
      return Set(applied.map(\.id))
    }
    guard HarnessCLIQuota.isAgyDefaultModel(model),
      HarnessCLIQuota.agyFamily(for: completedModel) == nil
    else { return [] }
    let geminiPools = quota.pools.filter { $0.agyFamily == "gemini" }
    guard geminiPools.count == 1, let only = geminiPools.first,
      !quota.isPartial || only.isAgySharedFamilyPool(family: "gemini")
    else { return [] }
    return [only.id]
  }
}

enum HarnessUsageSignal: Equatable, Sendable {
  case agyRetrySucceeded(HarnessAgyManualRetry, completedModel: String?)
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
