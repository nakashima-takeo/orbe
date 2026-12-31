import Foundation

struct HarnessListModelsReport: Encodable, Equatable {
  struct CLI: Encodable, Equatable {
    let cli: String
    let available: Bool
    let adapterError: String?
    let modelSource: String
    let currentModel: String?
    let models: [Model]
    let fetchError: String?
    let quota: Quota
  }

  struct Model: Encodable, Equatable {
    let id: String
    let name: String
    let efforts: [String]?
    let poolIds: [String]
    let available: Bool
    let overageFallback: Bool
    let reserved: Bool
    let thresholdReached: Bool
    let exhausted: Bool
  }

  struct Quota: Encodable, Equatable {
    let state: String
    let updatedAt: Date?
    let pools: [Pool]
    let reservedPoolIds: [String]
    let overage: Overage?
  }

  struct Pool: Encodable, Equatable {
    let poolId: String
    let label: String?
    let fiveHour: Window?
    let weekly: Window?
    let reserved: Bool
    let thresholdReached: Bool
    let exhausted: Bool
  }

  struct Policy: Encodable, Equatable {
    let thresholdPercent: Int
    let overage: String
  }

  struct Window: Encodable, Equatable {
    let usedPercent: Int?
    let resetsAt: Date?
    let status: String?
  }

  struct Overage: Encodable, Equatable {
    let poolId: String
    let label: String?
    let description: String?
    let availability: String
    let isUnlimited: Bool
    let meters: [OverageMeter]
  }

  struct OverageMeter: Encodable, Equatable {
    let meterId: String
    let label: String?
    let used: Double?
    let limit: Double?
    let remaining: Double?
    let unit: String?
    let usedPercent: Int?
    let resetsAt: Date?
    let status: String?
  }

  let policy: Policy
  let clis: [CLI]

  init(
    targets: [HarnessAgentKind],
    catalog: HarnessModelCatalogSnapshot,
    efforts: [HarnessAgentKind: [String: HarnessEffortCandidates]],
    fetchErrors: [HarnessAgentKind: String],
    policy context: HarnessFallbackPolicyContext
  ) {
    policy = Policy(
      thresholdPercent: context.threshold.rawValue, overage: context.overagePolicy.rawValue)
    clis = targets.map { kind in
      let entry = catalog.entry(for: kind)
      let quota = context.quotasByKind[kind] ?? .idle(kind)
      return CLI(
        cli: kind.rawValue,
        available: entry.isAdapterAvailable,
        adapterError: entry.adapterError.map {
          HarnessTextSanitizer.sanitizeErrorMessage(
            $0.errorDescription ?? "", fallback: HarnessMessages.modelProbeUnavailable)
        },
        modelSource: Self.sourceName(entry.optionSource),
        currentModel: entry.currentModel,
        models: entry.options.map { option in
          let evaluation = HarnessFallbackEvaluator.evaluate(
            kind: kind, model: option.value, policy: context)
          return Model(
            id: option.value,
            name: option.displayName,
            efforts: efforts[kind]?[option.value]?.fetchedOptions?.map(\.value),
            poolIds: evaluation.applicablePools.map(\.id),
            available: evaluation.isLaunchable,
            overageFallback: evaluation.canFallbackToOverage,
            reserved: evaluation.isReserved,
            thresholdReached: evaluation.isThresholdReached,
            exhausted: evaluation.isHardExhausted)
        },
        fetchError: fetchErrors[kind],
        quota: Self.quota(quota, kind: kind, context: context))
    }
  }

  func encodedJSON() throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    // swiftlint:disable:next optional_data_string_conversion
    return String(decoding: try encoder.encode(self), as: UTF8.self)
  }

  private static func sourceName(_ source: HarnessModelCatalogOptionSource) -> String {
    switch source {
    case .live: "live"
    case .cached: "cached"
    case .none: "none"
    }
  }

  private static func quota(
    _ quota: HarnessCLIQuota, kind: HarnessAgentKind, context: HarnessFallbackPolicyContext
  ) -> Quota {
    let reservedPoolIds = context.reservedPools.filter { $0.kind == kind }.map(\.poolId)
      .sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
    let state: String =
      switch quota.state {
      case .idle: "idle"
      case .loading: "loading"
      case .loaded: "loaded"
      case .unavailable: "unavailable"
      }
    return Quota(
      state: state,
      updatedAt: quota.updatedAt,
      pools: quota.activePools(at: context.now).map { pool in
        Pool(
          poolId: pool.id, label: pool.label, fiveHour: pool.fiveHour.map(window),
          weekly: pool.weekly.map(window),
          reserved: reservedPoolIds.contains(pool.id),
          thresholdReached: pool.reaches(threshold: context.threshold),
          exhausted: pool.isExhausted)
      },
      reservedPoolIds: reservedPoolIds,
      overage: quota.overage.map(overage))
  }

  private static func window(_ window: HarnessQuotaWindow) -> Window {
    Window(
      usedPercent: window.usedPercent, resetsAt: window.resetsAt,
      status: window.status.map(statusName))
  }

  private static func overage(_ overage: HarnessOverageQuota) -> Overage {
    let availability: String =
      switch overage.availability {
      case .available: "available"
      case .exhausted: "exhausted"
      case .unavailable: "unavailable"
      }
    return Overage(
      poolId: overage.poolId, label: overage.label, description: overage.description,
      availability: availability, isUnlimited: overage.isUnlimited,
      meters: overage.meters.map { meter in
        OverageMeter(
          meterId: meter.id, label: meter.label, used: meter.used, limit: meter.limit,
          remaining: meter.remaining, unit: meter.unit,
          usedPercent: meter.usedFraction.map { Int(($0 * 100).rounded()) },
          resetsAt: meter.resetsAt, status: meter.status.map(statusName))
      })
  }

  private static func statusName(_ status: HarnessQuotaWindowStatus) -> String {
    switch status {
    case .ok: "ok"
    case .warning: "warning"
    case .exceeded: "exceeded"
    }
  }
}
