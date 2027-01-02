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

  func verifiedRecovery(for adapter: HarnessAdapterCommand, model: String?) -> UInt64 {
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
    let usage = agyUsageByTarget[key.target]
    let confirmed = usage?.confirmed
    let resolved = confirmed ?? (usage?.schedule.failed != nil ? .unavailable(.agy) : nil)
    guard isRefreshingAgy(target: key.target) else { return resolved }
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
    var quotas = sharedQuotasByKind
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

  func invalidateAdapterConfiguration(
    for kind: HarnessAgentKind, scope: HarnessAdapterInvalidationScope = .all,
    advancesConfigurationGeneration: Bool = true
  ) {
    if advancesConfigurationGeneration {
      adapterConfiguration.invalidate(for: kind, scope: scope)
    }
    if let target = scope.scopedTarget {
      if kind == .agy {
        invalidateScopedAgyRefreshes(target)
        cancelAgyVerifications(matchingWorkspaces: target.workspaces)
        guard target.affectsFront else { return }
      } else {
        guard target.affectsFront else { return }
        cancelRefreshes(for: kind)
      }
    } else {
      if kind == .agy {
        cancelAgyVerifications(matchingWorkspaces: nil)
        agyAttempts.removeAll()
      }
      cancelRefreshes(for: kind)
    }
    if kind != .agy { schedules[kind] = nil }
    guard !isTerminating, !isAdapterMutating(kind) else { return }
    refresh(kinds: [kind], force: true)
  }

  private func invalidateScopedAgyRefreshes(
    _ target: HarnessAdapterInvalidationScope.ScopedTarget
  ) {
    for (key, running) in currentRefresh
    where key.kind == .agy && target.commands.includes(key.agyCommand) {
      let beforeCount = running.requestingWorkspaces.count
      running.requestingWorkspaces.subtract(target.workspaces)
      let removedWorkspace = running.requestingWorkspaces.count < beforeCount
      let replaced = target.affectsFront && key.agyCommand != customAdapterCommandProvider(.agy)
      let removedUnscoped = (target.includeUnscoped || replaced) && running.hasUnscopedRequester
      if target.includeUnscoped || replaced { running.hasUnscopedRequester = false }
      if !running.hasRequesters, removedWorkspace || removedUnscoped || replaced {
        detachRefresh(key)
      }
    }
  }

  func cancelRefreshes(for kind: HarnessAgentKind) {
    for (key, running) in currentRefresh where key.kind == kind {
      currentRefresh[key] = nil
      running.operation.task.cancel()
    }
    finishRefreshingIfIdle(kind)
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

extension HarnessUsageStore {
  struct RefreshOperation {
    let serial: UInt64
    let task: RefreshTask
  }

  @MainActor
  final class RunningRefresh {
    var operation: RefreshOperation
    var isConnected: Bool
    var isManual = false
    var requestingWorkspaces: Set<UUID> = []
    var hasUnscopedRequester = false

    init(operation: RefreshOperation, isConnected: Bool = false) {
      self.operation = operation
      self.isConnected = isConnected
    }

    var hasRequesters: Bool { hasUnscopedRequester || !requestingWorkspaces.isEmpty }

    func join(isManual: Bool, workspaceId: UUID?) {
      self.isManual = self.isManual || isManual
      if let workspaceId {
        requestingWorkspaces.insert(workspaceId)
      } else {
        hasUnscopedRequester = true
      }
    }

    func mergeRequesters(from other: RunningRefresh) {
      isManual = isManual || other.isManual
      requestingWorkspaces.formUnion(other.requestingWorkspaces)
      hasUnscopedRequester = hasUnscopedRequester || other.hasUnscopedRequester
    }

    func wait() async {
      while true {
        let current = operation
        _ = await current.task.value
        if current.serial == operation.serial { return }
      }
    }
  }
}
