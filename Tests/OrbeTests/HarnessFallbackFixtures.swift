import Foundation

@testable import Orbe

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

  static func status(
    _ kind: HarnessAgentKind, source: HarnessAdapterSource
  ) -> HarnessAdapterStatus {
    HarnessAdapterStatus(
      kind: kind, customCommand: nil, managedState: .notInstalled, detectedPath: nil,
      nodeToolchain: HarnessNodeToolchain(node: nil, npm: nil), resolution: .launchable(source),
      updateState: nil)
  }

  static func cachedOptions(_ values: [String]) -> HarnessModelCatalogResolvedOptions {
    .init(
      source: .cached,
      options: values.map { .init(value: $0, displayName: $0, displayValue: $0) })
  }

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

  static func verifiedAgyExhaustion(
    _ pool: HarnessQuotaPool, other: [HarnessQuotaPool] = [], querySerial: UInt64 = 1
  ) -> HarnessAgyExhaustionVerification {
    .exhausted(
      verified: .init(quota: quota(.agy, pools: other + [pool]), querySerial: querySerial),
      summary: HarnessQuotaExhaustionSummary(applicablePools: [pool]))
  }

  static func policy(
    threshold: HarnessFallbackThreshold = .limitOnly,
    overage: HarnessOveragePolicy = .never,
    reserved: Set<HarnessQuotaPoolKey> = [],
    quotas: [HarnessCLIQuota] = [],
    available: Set<HarnessAgentKind>? = Set(HarnessAgentKind.allCases),
    sources: [HarnessAgentKind: HarnessAdapterSource] = [:],
    modelHints: HarnessQuotaModelHints = .empty
  ) -> HarnessFallbackPolicyContext {
    HarnessFallbackPolicyContext(
      threshold: threshold, overagePolicy: overage, reservedPools: reserved,
      quotasByKind: Dictionary(uniqueKeysWithValues: quotas.map { ($0.kind, $0) }),
      adapterStatuses: available.map {
        statuses(available: $0).merging(
          sources.map { ($0, status($0, source: $1)) }, uniquingKeysWith: { $1 })
      },
      modelHints: modelHints, now: now)
  }

  @MainActor
  static func agyUsageStore(
    _ usedPercents: [(command: String, percent: Int)],
    frontCommand: String? = nil
  ) -> HarnessUsageStore {
    let provider = StubHarnessUsageProvider()
    let store = HarnessUsageStore(provider: provider)
    store.customAdapterCommandProvider = { _ in frontCommand }
    store.agyAdapterCommandProvider = { provider.agyAdapter(for: $0) }
    store.now = { now }
    for (command, percent) in usedPercents {
      load(agyUsage: percent, of: command, from: provider, into: store)
    }
    return store
  }

  @MainActor
  static func load(
    agyUsage percent: Int, of command: String, from provider: StubHarnessUsageProvider,
    into store: HarnessUsageStore
  ) {
    provider.outcomes.set([
      .agy: .loaded(pools: [pool("gemini", fiveHour: percent, resetsIn: nil)], overage: nil)
    ])
    let task = store.refresh(kinds: [.agy], customAdapterCommands: [.agy: command])
    HarnessEngineTestSupport.awaitMainVoid { await task.value }
  }

  static func candidate(_ kind: HarnessAgentKind, _ model: String) -> HarnessFallbackCandidate {
    HarnessFallbackCandidate(kind: kind, model: model)
  }
}
