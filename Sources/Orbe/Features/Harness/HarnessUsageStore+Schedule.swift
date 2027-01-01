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
    private var notQueried: TimeInterval?
    var failed: TimeInterval?
    var updated: TimeInterval?
    var attempted: TimeInterval?

    mutating func recordConfirmed(updated: Bool, at uptime: TimeInterval) {
      confirmed = uptime
      notQueried = nil
      failed = nil
      if updated { self.updated = uptime }
    }

    mutating func recordNotQueried(at uptime: TimeInterval) {
      notQueried = uptime
      failed = nil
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
        if within(notQueried, configuration.autoRefreshTTL) {
          return false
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

  struct RefreshKey: Hashable {
    let kind: HarnessAgentKind
    let agyCommand: String?
    let target: AgyTarget

    init(kind: HarnessAgentKind, agyCommand: String?, adapter: HarnessAdapterCommand? = nil) {
      self.kind = kind
      self.agyCommand = agyCommand
      target = AgyTarget(command: agyCommand, adapter: adapter)
    }

    var cwd: String? {
      guard case .resolved(let adapter) = target else { return nil }
      return adapter.agyLaunch?.cwd
    }
  }

  enum AgyTarget: Hashable {
    case resolved(HarnessAdapterCommand)
    case unresolved(String?)

    init(command: String?, adapter: HarnessAdapterCommand?) {
      self = adapter.map { .resolved($0.target) } ?? .unresolved(command)
    }

    func inDirectory(_ cwd: String) -> Self {
      switch self {
      case .resolved(let adapter): .resolved(adapter.inDirectory(cwd).target)
      case .unresolved: self
      }
    }
  }

  func verifiedRecovery(for adapter: HarnessAdapterCommand, model: String) -> UInt64 {
    guard let usage = agyUsageByTarget[.resolved(adapter.target)], let quota = usage.confirmed
    else { return 0 }
    if quota.state == .unavailable { return usage.latestQuerySerial }
    guard quota.state == .loaded, !quota.activePools(at: now()).contains(where: \.isExhausted)
    else { return 0 }
    return usage.latestQuerySerial
  }

  func agyQuota(
    for adapter: HarnessAdapterCommand, verified: HarnessVerifiedAgyQuota? = nil,
    model: String? = nil
  ) -> HarnessCLIQuota? {
    let usage = agyUsageByTarget[.resolved(adapter.target)]
    guard let verified else { return usage?.confirmed }
    let exhausted = verified.quota.exhaustionSummary(forModel: model, hints: .empty, at: now())
      .exhaustedPools
    return usage?.merging(verified.quota, since: verified.querySerial, preserving: exhausted)
      ?? verified.quota
  }

  func isRefreshingAgy(target: AgyTarget) -> Bool {
    currentRefresh.keys.contains { $0.kind == .agy && $0.target == target }
      || latestAgyVerification.keys.contains { target == .resolved($0.target) }
  }

  func isRefreshing(agyTarget: AgyTarget) -> Bool {
    currentRefresh.keys.contains { $0.kind != .agy } || isRefreshingAgy(target: agyTarget)
  }

  func canRefreshManually(agyTarget: AgyTarget) -> Bool {
    !isTerminating && !isRefreshing(agyTarget: agyTarget)
  }

  func displayedAgyQuota(command: String?, adapter: HarnessAdapterCommand?) -> HarnessCLIQuota? {
    let key = RefreshKey(kind: .agy, agyCommand: command, adapter: adapter)
    let confirmed = agyUsageByTarget[key.target]?.confirmed
    guard isRefreshingAgy(target: key.target) else { return confirmed }
    let base = confirmed ?? .idle(.agy)
    let state: HarnessQuotaLoadState =
      base.state == .idle || base.state == .unavailable ? .loading : base.state
    return HarnessCLIQuota(
      kind: .agy, state: state, pools: base.pools, updatedAt: base.updatedAt,
      isRefreshing: true, overage: base.overage, isPartial: base.isPartial)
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
    _ key: RefreshKey, policy: RefreshPolicy
  ) -> Bool {
    var schedule: Schedule
    let quota: HarnessCLIQuota
    if key.kind == .agy {
      let target = key.target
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
