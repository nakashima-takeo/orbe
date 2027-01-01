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
    private var inferred: Set<String> = []
    var schedule = Schedule()

    mutating func apply(
      _ incoming: HarnessCLIQuota, update: AgyUpdate, serial: UInt64, uptime: TimeInterval
    ) -> HarnessCLIQuota {
      var result = incoming
      switch update {
      case .query:
        latestQuerySerial = serial
        schedule.recordConfirmed(updated: incoming.state == .loaded, at: uptime)
        result = merge(incoming, since: serial, preserving: [])
      case .status:
        inferred.removeAll()
        serials.removeAll()
        for pool in incoming.pools {
          for (meter, _) in pool.agyWindows {
            serials[pool.id, default: [:]][meter] = serial
          }
        }
      case .limit(let period, let isInferred):
        if isInferred {
          if serials[period.poolId] == nil { inferred.insert(period.poolId) }
        } else {
          inferred.remove(period.poolId)
        }
        serials[period.poolId, default: [:]][period.meter] = serial
      case .cleared:
        for pool in confirmed?.pools ?? [] {
          let kept = result.pools.first { $0.id == pool.id }
          if kept == nil { inferred.remove(pool.id) }
          serials[pool.id] = kept.map { next in
            serials[pool.id, default: [:]].filter { next.agyWindows[$0.key] != nil }
          }
        }
      }
      confirmed = result
      return result
    }

    func merging(
      _ result: HarnessCLIQuota, since serial: UInt64, preserving exhausted: [HarnessQuotaPool]
    ) -> HarnessCLIQuota {
      var snapshot = self
      return snapshot.merge(result, since: serial, preserving: exhausted)
    }

    private mutating func merge(
      _ result: HarnessCLIQuota, since serial: UInt64, preserving exhausted: [HarnessQuotaPool]
    ) -> HarnessCLIQuota {
      var pools = result.pools
      var updates: [String: [HarnessQuotaPool.Meter: UInt64]] = [:]
      var unresolved = Set<String>()
      for pool in pools {
        for (meter, _) in pool.agyWindows {
          updates[pool.id, default: [:]][meter] = serial
        }
      }
      for pool in confirmed?.pools ?? [] {
        let matches = result.pools.filter { $0.agyFamily == pool.id }
        let resolved = inferred.contains(pool.id) && matches.count == 1 ? matches.first : nil
        let id = resolved?.id ?? pool.id
        for (meter, window) in pool.agyWindows {
          guard let stamp = serials[pool.id]?[meter], stamp > (updates[id]?[meter] ?? serial),
            window.isExhausted
              || !exhausted.contains(where: {
                $0.id == id && $0.agyWindows[meter]?.isExhausted == true
              })
          else { continue }
          let period = HarnessQuotaPool.PoolDescriptor(
            poolId: id, label: resolved?.label ?? pool.label, meter: meter)
          pools = HarnessQuotaPool.replacing(in: pools, descriptor: period, window: window)
          updates[id, default: [:]][meter] = stamp
          if inferred.contains(pool.id), resolved == nil,
            !result.pools.contains(where: { $0.id == id })
          {
            unresolved.insert(id)
          }
        }
      }
      serials = updates
      inferred = unresolved
      guard pools != result.pools else { return result }
      return HarnessCLIQuota(
        kind: .agy, state: .loaded, pools: pools,
        updatedAt: result.updatedAt ?? confirmed?.updatedAt,
        isRefreshing: false, overage: result.overage, isPartial: result.state != .loaded)
    }
  }
}

extension HarnessQuotaPool {
  var agyWindows: [Meter: HarnessQuotaWindow] {
    [.fiveHour: fiveHour, .weekly: weekly].compactMapValues { $0 }
  }
}
