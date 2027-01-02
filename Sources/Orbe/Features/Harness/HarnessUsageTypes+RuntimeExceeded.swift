import Foundation

extension HarnessCLIQuota {
  func applyingRuntimeExceeded(
    _ detail: HarnessTurnQuotaExceeded,
    model: String?,
    hints: HarnessQuotaModelHints,
    at now: Date, manualRetrySerial: UInt64? = nil
  ) -> HarnessCLIQuota? {
    func confirmed(
      _ pools: [HarnessQuotaPool], _ overage: HarnessOverageQuota?, addedPool: Bool = false
    ) -> HarnessCLIQuota {
      HarnessCLIQuota(
        kind: kind, state: .loaded, pools: pools, updatedAt: now, isRefreshing: false,
        overage: overage,
        isPartial: kind == .agy && (state != .loaded || isPartial || addedPool))
    }
    let base = state == .loaded ? pools : []
    if var patched = HarnessOverageQuota.applyingRuntimeExceeded(detail, kind: kind, to: overage) {
      patched.runtimeRejection = runtimeRejection(
        forModel: model, hints: hints, overage: patched, at: now)
      return confirmed(base, patched)
    }
    let identifiesPool =
      detail.poolId != nil || detail.meterId != nil
      || (kind == .claude && detail.rateLimit?.rateLimitType != nil)
    guard identifiesPool || kind == .agy else { return nil }
    if kind == .claude, let rateLimit = detail.rateLimit,
      let type = rateLimit.rateLimitType,
      let descriptor = HarnessQuotaPool.claudePoolDescriptor(for: type),
      detail.poolId == nil || detail.poolId == descriptor.poolId,
      let window = HarnessQuotaWindow(
        usedFraction: rateLimit.utilization ?? 1.0,
        resetsAt: rateLimit.resetsAt ?? detail.resetsAt, status: .exceeded)
    {
      return confirmed(
        HarnessQuotaPool.replacing(in: base, descriptor: descriptor, window: window), overage)
    }
    guard
      let target = runtimeExceededTarget(detail, model: model, hints: hints, base: base, at: now)
    else { return nil }
    let incoming = HarnessQuotaPool(
      id: target.poolId, label: target.label, fiveHour: nil, weekly: nil,
      isInferredID: target.isInferredID)
    let existing =
      kind == .agy
      ? base.matching(incoming).map { base[$0] }
      : base.first { $0.id == target.poolId }
    let existingWindow: HarnessQuotaWindow? =
      switch target.meter {
      case .fiveHour: existing?.fiveHour
      case .weekly, .weeklyOverageIncluded: existing?.weekly
      }
    let reset = detail.resetsAt ?? existingWindow?.resetsAt.flatMap { $0 > now ? $0 : nil }
    guard
      let window = HarnessQuotaWindow(
        usedFraction: 1.0,
        resetsAt: kind == .agy ? reset.flatMap { $0 > now ? $0 : nil } : reset,
        status: .exceeded, manualRetrySerial: manualRetrySerial)
    else { return confirmed(base, overage) }
    let addedPool = existing == nil || existing?.narrowsSharedInferredPool(to: incoming) == true
    return confirmed(
      HarnessQuotaPool.replacing(
        in: base, descriptor: target, window: window, matchesAgyFamily: kind == .agy),
      overage, addedPool: addedPool)
  }

  private func runtimeRejection(
    forModel model: String?,
    hints: HarnessQuotaModelHints,
    overage: HarnessOverageQuota,
    at now: Date
  ) -> HarnessOverageRuntimeRejection {
    let prePruned = applicablePools(forModel: model, hints: hints, at: nil)
    let windows = prePruned.flatMap { [$0.fiveHour, $0.weekly, $0.weeklyOverageIncluded] }
    let resets = windows.compactMap { $0?.resetsAt } + overage.meters.compactMap(\.resetsAt)
    let expiresAt =
      resets.filter { $0 > now }.min()
      ?? now.addingTimeInterval(HarnessOverageRuntimeRejection.fallbackTTL)
    return HarnessOverageRuntimeRejection(
      rejectedAt: now, scopedPoolIds: Set(prePruned.map(\.id)), expiresAt: expiresAt)
  }

  func agyExceededPoolId(_ detail: HarnessTurnQuotaExceeded, model: String?) -> String? {
    if let id = detail.poolId { return id }
    if let family = Self.agyTargetFamily(for: model) {
      let matches = pools.filter { $0.agyFamily == family }
      guard matches.count <= 1 else { return nil }
      if let matched = matches.first {
        if isPartial, !matched.isAgySharedFamilyPool(family: family) {
          guard !Self.isAgyDefaultModel(model),
            !applicableAgyPools(forModel: model, candidates: [matched]).isEmpty
          else { return nil }
        }
        return matched.id
      }
      if let single = agySingleGenericPool { return single.id }
      return family
    }
    return agySingleGenericPool?.id
  }

  func runtimeExceededTarget(
    _ detail: HarnessTurnQuotaExceeded,
    model: String?,
    hints: HarnessQuotaModelHints,
    base: [HarnessQuotaPool],
    at now: Date
  ) -> HarnessQuotaPool.PoolDescriptor? {
    let slot: (HarnessQuotaPool?) -> HarnessQuotaPool.Meter = { pool in
      if pool?.fiveHour != nil { return .fiveHour }
      return pool?.weekly != nil ? .weekly : .fiveHour
    }
    switch kind {
    case .claude:
      if let descriptor = [detail.meterId, detail.poolId].compactMap({ $0 })
        .lazy.compactMap(HarnessQuotaPool.claudePoolDescriptor).first
      {
        return descriptor
      }
      let poolId = HarnessQuotaPool.claudeBasePoolId
      return .init(poolId: poolId, label: nil, meter: slot(base.first { $0.id == poolId }))
    case .codex:
      let poolId =
        detail.poolId ?? applicablePools(forModel: model, hints: hints, at: now).first?.id
        ?? HarnessQuotaPool.codexBasePoolId
      let existing = base.first { $0.id == poolId }
      let meter: HarnessQuotaPool.Meter =
        switch detail.meterId {
        case "primary": .fiveHour
        case "secondary": .weekly
        default: slot(existing)
        }
      return .init(poolId: poolId, label: existing?.label, meter: meter)
    case .agy:
      guard let poolId = agyExceededPoolId(detail, model: model) else { return nil }
      let inferred = detail.poolId == nil
      let probe = HarnessQuotaPool(
        id: poolId, label: nil, fiveHour: nil, weekly: nil, isInferredID: inferred)
      let existing = base.matching(probe).map { base[$0] }
      let meter: HarnessQuotaPool.Meter =
        switch detail.meterId {
        case "primary": .fiveHour
        case "secondary": .weekly
        default: slot(existing)
        }
      let isInferredID = inferred && (existing?.isInferredID ?? true)
      return .init(poolId: poolId, label: existing?.label, meter: meter, isInferredID: isInferredID)
    }
  }
}
