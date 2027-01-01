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
      if let index = pools.matching(limit) {
        let previous = pools[index]
        let identity = inferred ? previous : limit
        pools[index] = previous.identified(by: identity).replacing(period.meter, with: window)
        let stamps = serials.removeValue(forKey: previous.id) ?? [:]
        serials[identity.id] = stamps
        serials[identity.id]?[period.meter] = serial
      } else {
        pools.append(limit.replacing(period.meter, with: window))
        serials[limit.id] = [period.meter: serial]
      }
      return incoming.withAgyPools(pools)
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
      for pool in pools {
        updates[pool.id] = pool.agyWindows.mapValues { _ in serial }
      }
      for (priorIndex, pool) in previous.enumerated() {
        let match = result.pools.matching(pool).flatMap { index -> Int? in
          previous.matching(result.pools[index]) == priorIndex ? index : nil
        }
        let incoming = match.map { result.pools[$0] }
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
        for (meter, window) in pool.agyWindows {
          guard let stamp = stamps[meter],
            stamp > serial || (status && incoming != nil && periods[meter] == nil),
            window.isExhausted
              || !exhausted.contains(where: {
                $0.id == incoming?.id && $0.agyWindows[meter]?.isExhausted == true
              })
          else { continue }
          merged = merged.replacing(meter, with: window)
          periods[meter] = stamp
        }
        guard merged.hasAnyWindow else { continue }
        if let match { pools[match] = merged } else { pools.append(merged) }
        updates[merged.id] = periods
      }
      serials = updates
      guard pools != result.pools else { return result }
      return result.withAgyPools(pools, fallbackDate: confirmed?.updatedAt)
    }
  }
}

private extension HarnessCLIQuota {
  func withAgyPools(_ pools: [HarnessQuotaPool], fallbackDate: Date? = nil) -> Self {
    Self(
      kind: .agy, state: .loaded, pools: pools, updatedAt: updatedAt ?? fallbackDate,
      isRefreshing: false, overage: overage, isPartial: isPartial || state != .loaded)
  }
}

private extension [HarnessQuotaPool] {
  func matching(_ pool: HarnessQuotaPool) -> Int? {
    if let exact = firstIndex(where: { $0.id == pool.id }) { return exact }
    guard let family = pool.agyFamily else { return nil }
    let matches = indices.filter { self[$0].agyFamily == family }
    guard matches.count == 1, let index = matches.first,
      pool.isInferredID || self[index].isInferredID
    else { return nil }
    return index
  }
}

extension HarnessQuotaPool {
  fileprivate func identified(by pool: Self) -> Self {
    Self(
      id: pool.id, label: pool.label ?? label, fiveHour: fiveHour, weekly: weekly,
      isInferredID: pool.isInferredID)
  }

  var agyWindows: [Meter: HarnessQuotaWindow] {
    [.fiveHour: fiveHour, .weekly: weekly].compactMapValues { $0 }
  }
}
