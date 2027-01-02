import Foundation

struct HarnessFallbackPolicyContext: Equatable, Sendable {
  let threshold: HarnessFallbackThreshold
  let overagePolicy: HarnessOveragePolicy
  let reservedPools: Set<HarnessQuotaPoolKey>
  var quotasByKind: [HarnessAgentKind: HarnessCLIQuota]
  let adapterStatuses: [HarnessAgentKind: HarnessAdapterStatus]?
  var modelHints: HarnessQuotaModelHints
  let now: Date

  func overridingClaudeChoice(_ choice: HarnessModelChoice?) -> Self {
    var policy = self
    policy.modelHints = modelHints.overriding(with: choice)
    return policy
  }

  func resolving(
    _ kind: HarnessAgentKind, with options: HarnessModelCatalogResolvedOptions
  ) -> Self {
    guard kind == .claude, !options.options.isEmpty else { return self }
    var policy = self
    policy.modelHints = options.quotaHints
    return policy
  }
}

enum HarnessCandidateUnavailability: Equatable, Sendable {
  case adapterUnavailable(HarnessAdapterError)
  case reserved(poolIds: [String])
  case quotaReached(
    reachedPools: [HarnessQuotaPool],
    isHardLimit: Bool,
    limitingSlot: HarnessQuotaPool.Slot?,
    recoveryAt: Date?,
    overageExhausted: Bool
  )
  case manualRetryRequired(HarnessAgyManualRetry.Limit)
}

struct HarnessQuotaThresholdRecovery: Equatable, Sendable {
  let slot: HarnessQuotaPool.Slot
  let window: HarnessQuotaWindow
  var recoveryAt: Date? { window.resetsAt }

  init?(reachedIn pools: [HarnessQuotaPool], threshold: HarnessFallbackThreshold) {
    let allReached = pools.flatMap { pool in
      [(HarnessQuotaPool.Slot.fiveHour, pool.fiveHour), (.weekly, pool.weekly)]
        .compactMap { slot, window in
          window.flatMap { $0.reaches(threshold: threshold) ? (slot: slot, window: $0) : nil }
        }
    }
    let trackable = allReached.filter { $0.window.manualRetrySerial == nil }
    let reached = trackable.isEmpty ? allReached : trackable
    func order(_ entry: (slot: HarnessQuotaPool.Slot, window: HarnessQuotaWindow)) -> (Date, Int) {
      (entry.window.resetsAt ?? .distantFuture, entry.slot == .weekly ? 1 : 0)
    }
    guard let limiting = reached.max(by: { order($0) < order($1) }) else { return nil }
    slot = limiting.slot
    window = limiting.window
  }
}

struct HarnessFallbackLaunchContext {
  let config: HarnessConfigSnapshot
  let policy: HarnessFallbackPolicyContext
}

struct HarnessCandidateEvaluation: Equatable, Sendable {
  let kind: HarnessAgentKind
  let model: String?
  let isAdapterAvailable: Bool
  let adapterError: HarnessAdapterError?
  let applicablePools: [HarnessQuotaPool]
  let reservedPoolIds: [String]
  let reachedPools: [HarnessQuotaPool]
  let exhaustedPools: [HarnessQuotaPool]
  let runtimeOverageRejected: Bool
  let canFallbackToOverage: Bool
  let usingOverage: Bool
  let unavailability: HarnessCandidateUnavailability?

  var retryLimit: HarnessAgyManualRetry.Limit? {
    if case .manualRetryRequired(let limit) = unavailability { return limit }
    return nil
  }

  var isUsable: Bool { unavailability == nil }
  var isLaunchable: Bool { isUsable || canFallbackToOverage }
  var requiresManualRetry: Bool { retryLimit != nil }

  var isReserved: Bool { !reservedPoolIds.isEmpty }
  var isThresholdReached: Bool { !reachedPools.isEmpty || runtimeOverageRejected }
  var isHardExhausted: Bool { !exhaustedPools.isEmpty || runtimeOverageRejected }
}

struct HarnessChainResolution: Equatable, Sendable {
  let chain: [HarnessFallbackCandidate]
  let evaluations: [HarnessCandidateEvaluation]
  let selectedIndex: Int?

  var selected: HarnessFallbackCandidate? { selectedIndex.map { chain[$0] } }

  var isPlanSelected: Bool { selectedIndex.map { evaluations[$0].isUsable } ?? false }

  var earliestRecoveryAt: Date? { evaluations.earliestRecoveryAt }

  var hasQuotaReachedCandidate: Bool {
    evaluations.contains { evaluation in
      switch evaluation.unavailability {
      case .quotaReached, .manualRetryRequired: true
      case .adapterUnavailable, .reserved, nil: false
      }
    }
  }

  var hasAdapterProblemOnly: Bool {
    guard selectedIndex == nil, !evaluations.isEmpty else { return false }
    return evaluations.allSatisfy { evaluation in
      if case .adapterUnavailable = evaluation.unavailability { return true }
      return false
    }
  }
}

extension [HarnessCandidateEvaluation] {
  var earliestRecoveryAt: Date? {
    compactMap { evaluation -> Date? in
      switch evaluation.unavailability {
      case .quotaReached(_, _, _, let recoveryAt?, _): recoveryAt
      case .quotaReached, .manualRetryRequired, .adapterUnavailable, .reserved, nil: nil
      }
    }.min()
  }
}

enum HarnessFallbackEvaluator {
  static func evaluate(
    kind: HarnessAgentKind, model: String?, policy: HarnessFallbackPolicyContext
  ) -> HarnessCandidateEvaluation {
    let status = policy.adapterStatuses?[kind]
    let isAdapterAvailable = policy.adapterStatuses == nil || status?.isAvailable == true
    let adapterError = status?.resolutionError
    let quota = policy.quotasByKind[kind]
    let applicable =
      quota?.applicablePools(forModel: model, hints: policy.modelHints, at: policy.now) ?? []
    let prePruned =
      quota?.applicablePools(forModel: model, hints: policy.modelHints, at: nil) ?? []
    let applicableIdSet = Set(applicable.map(\.id))
    let reservationPools = applicable + prePruned.filter { !applicableIdSet.contains($0.id) }
    let knownPoolIds = Set(quota?.pools.map(\.id) ?? [])
    let reservedPoolIds = HarnessQuotaPool.reservedPoolIdsForModel(
      kind: kind, model: model, hints: policy.modelHints, applicablePools: reservationPools,
      reservedPools: policy.reservedPools, knownPoolIds: knownPoolIds)
    let reached = applicable.filter { $0.reaches(threshold: policy.threshold) }
    let exhausted = applicable.filter(\.isExhausted)
    let runtimeRejected =
      quota?.isRuntimeOverageRejectionActive(
        forModel: model, hints: policy.modelHints, at: policy.now) == true
    let isPlanAvailable = isAdapterAvailable && reservedPoolIds.isEmpty
    let canFallbackToOverage =
      isPlanAvailable && !reached.isEmpty && !runtimeRejected
      && policy.overagePolicy == .afterPlan && quota?.overage?.availability == .available

    let unavailability: HarnessCandidateUnavailability?
    if !isAdapterAvailable {
      unavailability = .adapterUnavailable(adapterError ?? .adapterNotInstalled(kind))
    } else if !reservedPoolIds.isEmpty {
      unavailability = .reserved(poolIds: reservedPoolIds)
    } else if !reached.isEmpty || runtimeRejected {
      if let retryLimit = agyRetryLimit(
        kind: kind, canFallbackToOverage: canFallbackToOverage, runtimeRejected: runtimeRejected,
        reached: reached, threshold: policy.threshold)
      {
        unavailability = .manualRetryRequired(retryLimit)
      } else {
        let recovery = HarnessQuotaThresholdRecovery(
          reachedIn: reached, threshold: policy.threshold)
        let recoveryAt: Date? =
          if let recovery {
            recovery.recoveryAt
          } else {
            runtimeRejectionRecoveryAt(applicable: applicable, quota: quota, now: policy.now)
          }
        unavailability = .quotaReached(
          reachedPools: reached,
          isHardLimit: !exhausted.isEmpty || runtimeRejected,
          limitingSlot: recovery?.slot,
          recoveryAt: recoveryAt,
          overageExhausted: runtimeRejected || quota?.overage?.availability == .exhausted)
      }
    } else {
      unavailability = nil
    }
    return HarnessCandidateEvaluation(
      kind: kind, model: model, isAdapterAvailable: isAdapterAvailable,
      adapterError: adapterError, applicablePools: applicable, reservedPoolIds: reservedPoolIds,
      reachedPools: reached, exhaustedPools: exhausted, runtimeOverageRejected: runtimeRejected,
      canFallbackToOverage: canFallbackToOverage,
      usingOverage: canFallbackToOverage && !exhausted.isEmpty, unavailability: unavailability)
  }

  private static func agyRetryLimit(
    kind: HarnessAgentKind,
    canFallbackToOverage: Bool,
    runtimeRejected: Bool,
    reached: [HarnessQuotaPool],
    threshold: HarnessFallbackThreshold
  ) -> HarnessAgyManualRetry.Limit? {
    guard kind == .agy, !canFallbackToOverage, !runtimeRejected else { return nil }
    let reachedWindows = reached.flatMap(\.windows).filter { $0.reaches(threshold: threshold) }
    guard !reachedWindows.isEmpty, reachedWindows.allSatisfy({ $0.manualRetrySerial != nil })
    else { return nil }
    return HarnessAgyManualRetry.Limit(
      pools: reached.compactMap {
        HarnessAgyManualRetry.PoolLimit(pool: $0, threshold: threshold)
      })
  }

  static func resolve(
    chain: [HarnessFallbackCandidate], policy: HarnessFallbackPolicyContext,
    verifiedModels: [HarnessFallbackCandidateKey: String?] = [:]
  ) -> HarnessChainResolution {
    let evaluations = chain.map { candidate in
      let model = verifiedModels[candidate.key, default: candidate.model]
      return evaluate(kind: candidate.kind, model: model, policy: policy)
    }
    return HarnessChainResolution(
      chain: chain, evaluations: evaluations,
      selectedIndex: evaluations.firstIndex(where: \.isUsable)
        ?? evaluations.firstIndex(where: \.canFallbackToOverage))
  }

  private static func runtimeRejectionRecoveryAt(
    applicable: [HarnessQuotaPool], quota: HarnessCLIQuota?, now: Date
  ) -> Date? {
    let resets =
      applicable.flatMap(\.windows).compactMap(\.resetsAt)
      + (quota?.overage?.meters.compactMap(\.resetsAt) ?? [])
    return resets.filter { $0 > now }.min()
  }
}

enum HarnessRootLaunchResolution: Equatable, Sendable {
  case launch(
    kind: HarnessAgentKind, model: String?, initialModelMode: HarnessACPInitialModelMode,
    didFallback: Bool)
  case adapterError(HarnessAdapterError)
  case allCandidatesUnavailable(HarnessChainResolution)
}

enum HarnessFallbackResolver {
  static let maxInvalidatedModelProbeRetries = 3

  static func modelProbeConditionForEmptyOptions(
    kind: HarnessAgentKind,
    explicitEffort: String?,
    adapterStatuses: [HarnessAgentKind: HarnessAdapterStatus]?,
    probe: HarnessModelProbeResult?
  ) -> HarnessModelProbeCondition? {
    let answersProbe = adapterStatuses.map { $0[kind]?.answersModelProbe == true } ?? true
    let needsProbe =
      probe == nil || (probe == .invalidated && explicitEffort != nil && answersProbe)
    guard needsProbe else { return nil }
    return explicitEffort == nil ? .modelsMissing : .always
  }

  static func resolveRootLaunch(
    kind: HarnessAgentKind?,
    model: String?,
    chain: [HarnessFallbackCandidate],
    policy: HarnessFallbackPolicyContext, retryLimit: HarnessAgyManualRetry.Limit? = nil
  ) -> HarnessRootLaunchResolution {
    let draftMode: HarnessACPInitialModelMode = model != nil ? .required : .fallbackToCurrent
    var draftEvaluation: HarnessCandidateEvaluation?
    if let kind {
      let evaluation = HarnessFallbackEvaluator.evaluate(kind: kind, model: model, policy: policy)
      let matchesRetry =
        retryLimit.flatMap { permitted in evaluation.retryLimit?.isCovered(by: permitted) } == true
      if evaluation.isUsable || matchesRetry {
        return .launch(kind: kind, model: model, initialModelMode: draftMode, didFallback: false)
      }
      draftEvaluation = evaluation
    }
    guard !chain.isEmpty else {
      if let evaluation = draftEvaluation, evaluation.requiresManualRetry {
        return .allCandidatesUnavailable(
          .init(
            chain: [HarnessFallbackCandidate(kind: evaluation.kind, model: evaluation.model ?? "")],
            evaluations: [evaluation], selectedIndex: nil))
      }
      if let kind, draftEvaluation?.isAdapterAvailable == true {
        return .launch(kind: kind, model: model, initialModelMode: draftMode, didFallback: false)
      }
      if let error = draftEvaluation?.adapterError {
        return .adapterError(error)
      }
      if let kind {
        return .adapterError(.adapterNotInstalled(kind))
      }
      return .adapterError(
        HarnessAdapterResolver.representativeError(from: policy.adapterStatuses ?? [:]))
    }
    let resolution = HarnessFallbackEvaluator.resolve(chain: chain, policy: policy)
    if !resolution.isPlanSelected, let kind, draftEvaluation?.canFallbackToOverage == true {
      return .launch(kind: kind, model: model, initialModelMode: draftMode, didFallback: false)
    }
    guard let selected = resolution.selected else { return .allCandidatesUnavailable(resolution) }
    return .launch(
      kind: selected.kind, model: selected.model, initialModelMode: .required, didFallback: true)
  }
}
