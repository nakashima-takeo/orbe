import Foundation

struct HarnessFallbackConditions: Equatable, Sendable {
  let threshold: HarnessFallbackThreshold
  let overagePolicy: HarnessOveragePolicy

  static let defaults = Self(
    threshold: HarnessFallbackThreshold.defaultValue,
    overagePolicy: HarnessOveragePolicy.defaultValue)
}

@MainActor
struct HarnessFallbackPolicyReader {
  var signals: HarnessFallbackPolicySignals?
  var readConditions: () -> HarnessFallbackConditions = { .defaults }
  var reservedPools: () -> Set<HarnessQuotaPoolKey> = { [] }
  var modelHints: () -> HarnessQuotaModelHints = { .empty }
  var canEditReserve: () -> Bool = { false }
  var setReserved: (_ reserved: Bool, _ pool: HarnessQuotaPoolKey) -> Void = { _, _ in }
  var openSettings: () -> Void = {}

  var revision: UInt64 { signals?.revision ?? 0 }

  var conditions: HarnessFallbackConditions { readConditions() }

  func isReserved(kind: HarnessAgentKind, poolId: String) -> Bool {
    reservedPools().contains(HarnessQuotaPoolKey(kind: kind, poolId: poolId))
  }

  func context(
    quotasByKind: [HarnessAgentKind: HarnessCLIQuota],
    adapterStatuses: [HarnessAgentKind: HarnessAdapterStatus]? = nil,
    modelHints: HarnessQuotaModelHints? = nil, now: Date
  ) -> HarnessFallbackPolicyContext {
    let conditions = conditions
    return HarnessFallbackPolicyContext(
      threshold: conditions.threshold,
      overagePolicy: conditions.overagePolicy,
      reservedPools: reservedPools(),
      quotasByKind: quotasByKind,
      adapterStatuses: adapterStatuses,
      modelHints: modelHints ?? self.modelHints(),
      now: now)
  }
}
