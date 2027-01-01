import Foundation

extension HarnessUsageStore {
  struct Configuration: Sendable {
    static let `default` = Configuration(
      autoRefreshTTL: 300,
      failedRetryCooldown: 30,
      turnEndLiveCooldown: 15,
      turnEndStandaloneCooldown: 60,
      liveQuotaTimeout: 8,
      standaloneProbeTimeout: 10
    )
    let autoRefreshTTL: TimeInterval
    let failedRetryCooldown: TimeInterval
    let turnEndLiveCooldown: TimeInterval
    let turnEndStandaloneCooldown: TimeInterval
    let liveQuotaTimeout: TimeInterval
    let standaloneProbeTimeout: TimeInterval
  }

  enum RefreshPolicy: Equatable {
    case forced
    case staleAuto
    case liveOnly(cooldown: TimeInterval)
    case standaloneCooldowned(cooldown: TimeInterval)
  }

  struct Schedule {
    private var confirmed: TimeInterval?
    var failed: TimeInterval?
    var updated: TimeInterval?
    var attempted: TimeInterval?

    mutating func recordConfirmed(updated: Bool, at uptime: TimeInterval) {
      confirmed = uptime
      failed = nil
      if updated { self.updated = uptime }
    }

    func shouldAttempt(
      configuration: Configuration,
      policy: RefreshPolicy,
      quota: HarnessCLIQuota,
      uptime: TimeInterval,
      now: Date
    ) -> Bool {
      let within: (TimeInterval?, TimeInterval) -> Bool = { stamp, interval in
        stamp.map { uptime - $0 < interval } ?? false
      }
      let isFreshLoaded = quota.state == .loaded && !quota.hasExpiredWindow(at: now)
      switch policy {
      case .forced:
        return true
      case .staleAuto:
        if let failedAt = failed {
          return !within(failedAt, configuration.failedRetryCooldown)
        }
        guard within(confirmed, configuration.autoRefreshTTL) else { return true }
        return quota.state == .loaded && !isFreshLoaded
      case .liveOnly(let cooldown):
        if within(failed, cooldown) || within(attempted, cooldown) { return false }
        let isSettled = quota.state != .loaded || isFreshLoaded
        if isSettled && within(confirmed, cooldown) { return false }
        return !(isFreshLoaded && within(updated, cooldown))
      case .standaloneCooldowned(let cooldown):
        return !within(updated, cooldown) && !within(attempted, cooldown)
      }
    }
  }

  enum AgyTarget: Hashable {
    case resolved(HarnessAdapterCommand)
    case unresolved(String?)

    init(command: String?, adapter: HarnessAdapterCommand?) {
      self = adapter.map { .resolved($0.target) } ?? .unresolved(command)
    }
  }

  struct AgyUsage {
    var confirmed: HarnessCLIQuota?
    var poolSerials: [String: UInt64] = [:]
    var querySerial: UInt64 = 0
    var schedule = Schedule()

    func merging(
      _ result: HarnessCLIQuota, since serial: UInt64,
      preserving exhausted: [HarnessQuotaPool] = []
    ) -> HarnessCLIQuota {
      let newer =
        confirmed?.pools.filter { pool in
          (poolSerials[pool.id] ?? 0) > serial
            && (pool.isExhausted || !exhausted.contains { $0.id == pool.id })
        } ?? []
      guard !newer.isEmpty else { return result }
      var pools = result.pools
      for pool in newer {
        if let index = pools.firstIndex(where: { $0.id == pool.id }) {
          pools[index] = pool
        } else {
          pools.append(pool)
        }
      }
      return HarnessCLIQuota(
        kind: .agy, state: .loaded, pools: pools,
        updatedAt: result.updatedAt ?? confirmed?.updatedAt,
        isRefreshing: false, overage: result.overage, isPartial: result.state != .loaded)
    }
  }

  func agyQuota(for adapter: HarnessAdapterCommand) -> HarnessCLIQuota? {
    agyUsageByTarget[.resolved(adapter.target)]?.confirmed
  }

  func launchQuotas(
    agyCommand: String?, cwd: String? = nil
  ) -> [HarnessAgentKind: HarnessCLIQuota] {
    let command = agyAdapterCommandProvider(agyCommand)
    let target = AgyTarget(
      command: agyCommand, adapter: cwd.map { command?.inDirectory($0) } ?? command)
    var quotas = quotasByKind
    quotas[.agy] = agyUsageByTarget[target]?.confirmed
    return quotas
  }

  func shouldAttempt(
    _ key: RefreshKey, policy: RefreshPolicy, adapterCommand: HarnessAdapterCommand?
  ) -> Bool {
    var schedule: Schedule
    let quota: HarnessCLIQuota
    if key.kind == .agy {
      let target = AgyTarget(command: key.agyCommand, adapter: adapterCommand)
      let usage = agyUsageByTarget[target]
      schedule = usage?.schedule ?? Schedule()
      schedule.attempted = agyAttempts[target]
      quota = usage?.confirmed ?? .idle(.agy)
    } else {
      schedule = schedules[key.kind, default: Schedule()]
      quota = self.quota(for: key.kind)
    }
    return schedule.shouldAttempt(
      configuration: configuration, policy: policy, quota: quota, uptime: monotonicNow(), now: now()
    )
  }

  static func fetchLiveQuota(
    _ conn: HarnessACPConnection,
    timeout: TimeInterval
  ) async -> Result<HarnessACPQuotaStatus, Error> {
    do {
      let status = try await withThrowingTaskGroup(of: HarnessACPQuotaStatus?.self) { group in
        group.addTask { try await conn.fetchQuotaStatus() }
        group.addTask {
          try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
          return nil
        }
        defer { group.cancelAll() }
        guard let first = try await group.next(), let status = first else {
          throw CancellationError()
        }
        return status
      }
      return .success(status)
    } catch {
      return .failure(error)
    }
  }
}
