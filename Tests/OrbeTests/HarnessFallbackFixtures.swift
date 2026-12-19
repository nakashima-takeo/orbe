import Foundation

@testable import Orbe

/// フォールバック判定のテストで使う利用枠・アダプタ診断・判定文脈。
enum HarnessFallbackFixtures {
  static let now = Date(timeIntervalSince1970: 1_800_000_000)

  static func statuses(
    available: Set<HarnessAgentKind> = Set(HarnessAgentKind.allCases)
  ) -> [HarnessAgentKind: HarnessAdapterStatus] {
    Dictionary(
      uniqueKeysWithValues: HarnessAgentKind.allCases.map { kind in
        (kind, DesignSceneFixtures.harnessAdapterStatus(kind, available: available.contains(kind)))
      })
  }

  /// `resetsIn` が `nil` なら解除時刻不明の窓。
  static func window(
    _ percent: Int, resetsIn: TimeInterval? = 3_600, exceeded: Bool = false
  ) -> HarnessQuotaWindow? {
    HarnessQuotaWindow(
      usedFraction: Double(percent) / 100, resetsAt: resetsIn.map { now.addingTimeInterval($0) },
      status: exceeded ? .exceeded : nil)
  }

  static func pool(
    _ id: String,
    label: String? = nil,
    fiveHour: Int? = nil,
    weekly: Int? = nil,
    resetsIn: TimeInterval? = 3_600
  ) -> HarnessQuotaPool {
    HarnessQuotaPool(
      id: id, label: label,
      fiveHour: fiveHour.flatMap { window($0, resetsIn: resetsIn) },
      weekly: weekly.flatMap { window($0, resetsIn: resetsIn) })
  }

  static func overage(
    _ kind: HarnessAgentKind,
    availability: HarnessOverageAvailability,
    rejectedPoolIds: Set<String>? = nil
  ) -> HarnessOverageQuota {
    HarnessOverageQuota(
      poolId: HarnessOverageQuota.poolId(for: kind) ?? "overage", label: nil, description: nil,
      availability: availability, isUnlimited: false, meters: [],
      runtimeRejection: rejectedPoolIds.map { ids in
        HarnessOverageRuntimeRejection(
          rejectedAt: now, scopedPoolIds: ids,
          expiresAt: now.addingTimeInterval(HarnessOverageRuntimeRejection.fallbackTTL))
      })
  }

  static func quota(
    _ kind: HarnessAgentKind,
    pools: [HarnessQuotaPool],
    overage: HarnessOverageQuota? = nil
  ) -> HarnessCLIQuota {
    HarnessCLIQuota(
      kind: kind, state: .loaded, pools: pools, updatedAt: now, isRefreshing: false,
      overage: overage)
  }

  /// `available` が `nil` ならアダプタの可否を判定に含めない。
  static func policy(
    threshold: HarnessFallbackThreshold = .limitOnly,
    overage: HarnessOveragePolicy = .never,
    reserved: Set<HarnessQuotaPoolKey> = [],
    quotas: [HarnessCLIQuota] = [],
    available: Set<HarnessAgentKind>? = Set(HarnessAgentKind.allCases)
  ) -> HarnessFallbackPolicyContext {
    HarnessFallbackPolicyContext(
      threshold: threshold, overagePolicy: overage, reservedPools: reserved,
      quotasByKind: Dictionary(uniqueKeysWithValues: quotas.map { ($0.kind, $0) }),
      adapterStatuses: available.map { statuses(available: $0) }, now: now)
  }

  static func candidate(_ kind: HarnessAgentKind, _ model: String) -> HarnessFallbackCandidate {
    HarnessFallbackCandidate(kind: kind, model: model)
  }
}
