import Foundation

extension HarnessUsageStore {
  enum AgyUpdate {
    case query
    case status
    case limit(HarnessQuotaPool.PoolDescriptor, inferred: Bool)
    case cleared
  }

  struct AgyUsage {
    private(set) var confirmed: HarnessCLIQuota?
    private(set) var latestQuerySerial: UInt64 = 0
    private var serials: [String: [HarnessQuotaPool.Meter: UInt64]] = [:]
    var schedule = Schedule()

    mutating func apply(
      _ incoming: HarnessCLIQuota, update: AgyUpdate, serial: UInt64, uptime: TimeInterval
    ) -> HarnessCLIQuota {
      let result: HarnessCLIQuota
      switch update {
      case .query:
        latestQuerySerial = serial
        schedule.recordConfirmed(updated: incoming.state == .loaded, at: uptime)
        result = merge(incoming, since: serial, preserving: [])
      case .status:
        result = merge(incoming, since: serial, preserving: [], status: true)
      case .limit(let period, let inferred):
        result = applyingLimit(incoming, period: period, inferred: inferred, serial: serial)
      case .cleared:
        result = incoming
        for pool in confirmed?.pools ?? [] {
          let kept = result.pools.first { $0.id == pool.id }
          serials[pool.id] = kept.map { next in
            serials[pool.id, default: [:]].filter { next.agyWindows[$0.key] != nil }
          }
        }
      }
      confirmed = result
      return result
    }

    private mutating func applyingLimit(
      _ incoming: HarnessCLIQuota, period: HarnessQuotaPool.PoolDescriptor,
      inferred: Bool, serial: UInt64
    ) -> HarnessCLIQuota {
      guard let patch = incoming.pools.first(where: { $0.id == period.poolId }),
        let window = patch.agyWindows[period.meter]
      else { return incoming }
      var pools = confirmed?.pools ?? []
      let limit = HarnessQuotaPool(
        id: patch.id, label: patch.label, fiveHour: nil, weekly: nil, isInferredID: inferred)
      let addedPool: Bool
      if let index = pools.matching(limit) {
        let previous = pools[index]
        let identity = inferred ? previous : limit
        pools[index] = previous.identified(by: identity).replacing(period.meter, with: window)
        let stamps = serials.removeValue(forKey: previous.id) ?? [:]
        serials[identity.id] = stamps
        serials[identity.id]?[period.meter] = serial
        addedPool = previous.narrowsSharedInferredPool(to: limit)
      } else {
        pools.append(limit.replacing(period.meter, with: window))
        serials[limit.id] = [period.meter: serial]
        addedPool = true
      }
      return incoming.withAgyPools(pools, preservesPartial: addedPool)
    }

    func merging(
      _ result: HarnessCLIQuota, since serial: UInt64, preserving exhausted: [HarnessQuotaPool]
    ) -> HarnessCLIQuota {
      var snapshot = self
      return snapshot.merge(result, since: serial, preserving: exhausted)
    }

    private mutating func merge(
      _ result: HarnessCLIQuota, since serial: UInt64, preserving exhausted: [HarnessQuotaPool],
      status: Bool = false
    ) -> HarnessCLIQuota {
      let previous = confirmed?.pools ?? []
      var pools = result.pools
      var updates: [String: [HarnessQuotaPool.Meter: UInt64]] = [:]
      var carriedUnreportedPool = false
      var narrowedSharedInferredPool = false
      var matchedIncomingIndices: Set<Int> = []
      for pool in pools {
        updates[pool.id] = pool.agyWindows.mapValues { _ in serial }
      }
      for (priorIndex, pool) in previous.enumerated() {
        let match = result.pools.matching(pool).flatMap { index -> Int? in
          previous.matching(result.pools[index]) == priorIndex ? index : nil
        }
        if let match { matchedIncomingIndices.insert(match) }
        let incoming = match.map { result.pools[$0] }
        if status, let incoming, pool.narrowsSharedInferredPool(to: incoming) {
          narrowedSharedInferredPool = true
        }
        let stamps = serials[pool.id] ?? [:]
        var merged =
          incoming
          ?? HarnessQuotaPool(
            id: pool.id, label: pool.label, fiveHour: nil, weekly: nil,
            isInferredID: pool.isInferredID)
        var periods = updates[merged.id] ?? [:]
        if merged.isInferredID, !pool.isInferredID || (stamps.values.max() ?? 0) > serial {
          updates[merged.id] = nil
          merged = merged.identified(by: pool)
        }
        let supersededInferredByFormal =
          match == nil
          && recordSupersededInferredByFormal(
            pool, incoming: result.pools, matchedIndices: &matchedIncomingIndices)
        mergeWindows(
          from: pool,
          context: AgyWindowMergeContext(
            incoming: incoming, stamps: stamps, serial: serial,
            carriesStatus: status && result.state == .loaded,
            supersededInferredByFormal: supersededInferredByFormal, exhausted: exhausted),
          into: &merged, periods: &periods)
        guard merged.hasAnyWindow else { continue }
        if let match {
          pools[match] = merged
        } else {
          pools.append(merged)
          carriedUnreportedPool = true
        }
        updates[merged.id] = periods
      }
      serials = updates
      guard pools != result.pools || narrowedSharedInferredPool else { return result }
      let hasUnmatchedIncomingPool = matchedIncomingIndices.count < result.pools.count
      let preservesPartial =
        narrowedSharedInferredPool
        || (carriedUnreportedPool
          && (!status || confirmed?.isPartial == true || hasUnmatchedIncomingPool))
      return result.withAgyPools(
        pools, fallbackDate: confirmed?.updatedAt, preservesPartial: preservesPartial)
    }

    private func recordSupersededInferredByFormal(
      _ pool: HarnessQuotaPool, incoming: [HarnessQuotaPool], matchedIndices: inout Set<Int>
    ) -> Bool {
      guard pool.isInferredID, let family = pool.agyFamily else { return false }
      let formalIndices = incoming.indices.filter {
        !incoming[$0].isInferredID && incoming[$0].agyFamily == family
      }
      guard !formalIndices.isEmpty else { return false }
      if pool.isAgySharedFamilyPool(family: family) { return true }
      let tokens = pool.agySpecificTokens(family: family)
      var superseded = false
      for index in formalIndices {
        let candidate = incoming[index]
        if candidate.isAgySharedFamilyPool(family: family) {
          matchedIndices.insert(index)
          superseded = true
        } else if !tokens.isEmpty, candidate.agySpecificTokens(family: family) == tokens {
          superseded = true
        }
      }
      return superseded
    }

    private func mergeWindows(
      from pool: HarnessQuotaPool,
      context: AgyWindowMergeContext,
      into merged: inout HarnessQuotaPool,
      periods: inout [HarnessQuotaPool.Meter: UInt64]
    ) {
      for (meter, window) in pool.agyWindows {
        if let stamp = context.stamps[meter],
          stamp > context.serial
            || (context.carriesStatus && periods[meter] == nil
              && !context.supersededInferredByFormal),
          window.isExhausted
            || !context.exhausted.contains(where: {
              $0.id == context.incoming?.id && $0.agyWindows[meter]?.isExhausted == true
            })
        {
          merged = merged.replacing(meter, with: window)
          periods[meter] = stamp
        } else if context.carriesStatus,
          let existingSerial = window.manualRetrySerial,
          let incomingWindow = context.incoming?.agyWindows[meter],
          incomingWindow.manualRetrySerial != nil,
          let preserved = HarnessQuotaWindow(
            usedFraction: incomingWindow.usedFraction, resetsAt: incomingWindow.resetsAt,
            status: incomingWindow.status, manualRetrySerial: existingSerial)
        {
          merged = merged.replacing(meter, with: preserved)
        }
      }
    }
  }
}

private struct AgyWindowMergeContext {
  let incoming: HarnessQuotaPool?
  let stamps: [HarnessQuotaPool.Meter: UInt64]
  let serial: UInt64
  let carriesStatus: Bool
  let supersededInferredByFormal: Bool
  let exhausted: [HarnessQuotaPool]
}

private extension HarnessCLIQuota {
  func withAgyPools(
    _ pools: [HarnessQuotaPool], fallbackDate: Date? = nil, preservesPartial: Bool = false
  ) -> Self {
    Self(
      kind: .agy, state: .loaded, pools: pools, updatedAt: updatedAt ?? fallbackDate,
      isRefreshing: false, overage: overage,
      isPartial: isPartial || state != .loaded || preservesPartial)
  }
}
