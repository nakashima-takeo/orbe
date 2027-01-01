import Foundation

extension HarnessUsageStore {
  enum StandaloneSource {
    case configured(String?)
    case connected(HarnessAdapterCommand)
  }

  func run(
    key: RefreshKey, policy: RefreshPolicy, serial: UInt64,
    connection: HarnessACPConnection?, source: StandaloneSource
  ) async -> HarnessCLIQuota? {
    let kind = key.kind
    defer {
      inFlight[serial] = nil
      if currentRefresh[key]?.operation.serial == serial {
        currentRefresh[key] = nil
        finishRefreshingIfIdle(kind)
      }
    }
    if let connection {
      let result = await Self.fetchLiveQuota(connection, timeout: configuration.liveQuotaTimeout)
      guard isCurrent(serial, key: key) else { return nil }
      let manual = currentRefresh[key]?.isManual == true
      switch result {
      case .success(let status):
        applyACPQuotaStatus(status, for: kind, isManual: manual)
        return quota(for: kind)
      case .failure(let error):
        guard canFallBackToStandalone(kind: kind, policy: policy, error: error) else {
          recordFailedRefresh(for: key, isManual: manual)
          return nil
        }
        beginProbe(kind)
      }
    }
    let response: HarnessStandaloneQuotaResponse
    let connected: Bool
    switch source {
    case .connected(let connectedAgy):
      connected = true
      let usage = HarnessAgyUsageCommand(adapterCommand: connectedAgy)
      let outcome: HarnessUsageFetchOutcome =
        if let usage { await provider.fetchAgyQuota(usage) } else { .notQueried }
      response = .init(outcome: outcome, adapterCommand: connectedAgy)
    case .configured(let customAdapterCommand):
      connected = false
      response = await provider.fetchStandaloneQuota(
        for: kind, customAdapterCommand: customAdapterCommand)
    }
    endProbe(kind)
    guard isCurrent(serial, key: key) else { return nil }
    return applyStandaloneOutcome(
      response, for: key, isManual: currentRefresh[key]?.isManual == true, refreshSerial: serial,
      connected: connected)
  }

  func applyStandaloneOutcome(
    _ response: HarnessStandaloneQuotaResponse, for key: RefreshKey, isManual: Bool,
    refreshSerial: UInt64, connected: Bool = false
  ) -> HarnessCLIQuota? {
    let result = confirmedQuota(from: response.outcome, for: key.kind)
    if key.kind == .agy {
      guard
        connected
          || response.adapterCommand.hasSameTarget(as: agyAdapterCommandProvider(key.agyCommand))
      else { return result }
      let target = AgyTarget(command: key.agyCommand, adapter: response.adapterCommand)
      if let latest = agyUsageByTarget[target]?.latestQuerySerial, latest > refreshSerial {
        return result
      }
      if response.outcome == .notQueried {
        if isManual { onPolicyChange?(key, true) }
        return result
      }
    }
    guard let result else {
      recordFailedRefresh(for: key, agyAdapterCommand: response.adapterCommand, isManual: isManual)
      return nil
    }
    confirm(
      result, for: key, adapter: response.adapterCommand, serial: refreshSerial,
      isManual: isManual)
    return result
  }

  private func confirm(
    _ incoming: HarnessCLIQuota, for key: RefreshKey, adapter: HarnessAdapterCommand?,
    serial: UInt64, isManual: Bool, update: AgyUpdate = .query
  ) {
    var result = incoming
    let uptime = monotonicNow()
    let updated = incoming.state == .loaded
    var notify = false
    if key.kind == .agy {
      let target = AgyTarget(command: key.agyCommand, adapter: adapter)
      var usage = agyUsageByTarget[target] ?? AgyUsage()
      let previous = usage.confirmed
      result = usage.apply(incoming, update: update, serial: serial, uptime: uptime)
      agyUsageByTarget[target] = usage
      notify =
        isManual || previous?.state != result.state || previous?.pools != result.pools
        || previous?.overage != result.overage || previous?.isPartial != result.isPartial
    }
    if case .query = update {
      schedules[key.kind, default: Schedule()].recordConfirmed(updated: updated, at: uptime)
    }
    store(
      quota(for: key.kind), state: result.state, pools: result.pools, updatedAt: result.updatedAt,
      overage: result.overage, isManual: isManual, isPartial: result.isPartial)
    if notify { onPolicyChange?(key, isManual) }
  }

  func confirmedQuota(
    from outcome: HarnessUsageFetchOutcome, for kind: HarnessAgentKind
  ) -> HarnessCLIQuota? {
    switch outcome {
    case .loaded(let pools, let overage):
      HarnessCLIQuota(
        kind: kind, state: .loaded, pools: pools, updatedAt: now(), isRefreshing: false,
        overage: overage)
    case .unavailable: .unavailable(kind)
    case .failed, .notQueried: nil
    }
  }

  private func canFallBackToStandalone(
    kind: HarnessAgentKind,
    policy: RefreshPolicy,
    error: Error
  ) -> Bool {
    guard kind == .codex, policy == .forced || policy == .staleAuto,
      !Task.isCancelled, !isTerminating, !isAdapterMutating(kind)
    else { return false }
    switch error {
    case HarnessACPError.connectionClosed, HarnessACPError.processExited:
      return true
    default:
      return false
    }
  }

  private func isCurrent(_ serial: UInt64, key: RefreshKey) -> Bool {
    !isTerminating && !Task.isCancelled && currentRefresh[key]?.operation.serial == serial
  }

  func applyACPQuotaStatus(
    _ status: HarnessACPQuotaStatus, for kind: HarnessAgentKind,
    adapter: HarnessAdapterCommand? = nil, isManual: Bool = false
  ) {
    let serial = issueSerial()
    let manual =
      kind == .agy && adapter.map { HarnessAgyUsageCommand(adapterCommand: $0) == nil } == true
    let result = HarnessQuotaNormalizationResult(
      acpStatus: status, kind: kind,
      manualRetrySerial: manual ? serial : nil)
    let current = quota(for: kind)
    if kind == .agy, let adapter {
      let key = RefreshKey(
        kind: kind, agyCommand: adapter.customAdapterCommand, adapter: adapter)
      let quota = HarnessCLIQuota(
        kind: kind, state: result.hasQuota ? .loaded : .unavailable, pools: result.pools,
        updatedAt: result.hasQuota ? now() : nil, isRefreshing: false, overage: result.overage)
      confirm(
        quota, for: key, adapter: adapter, serial: serial, isManual: isManual,
        update: .status)
      return
    }
    if result.hasQuota {
      store(
        current, state: .loaded, pools: result.pools, updatedAt: now(), overage: result.overage,
        isManual: isManual)
    } else {
      store(
        current, state: .unavailable, pools: [], updatedAt: nil, overage: result.overage,
        isManual: isManual)
    }
    schedules[kind, default: Schedule()].recordConfirmed(
      updated: result.hasQuota, at: monotonicNow())
  }

  func applyClaudeRateLimitPatch(_ rateLimit: HarnessACPClaudeRateLimit) {
    let current = quota(for: .claude)
    let base = current.state == .loaded ? current.pools : []
    if let overage = HarnessOverageQuota.applyingClaudeRateLimit(rateLimit, to: current.overage) {
      store(current, state: .loaded, pools: base, updatedAt: now(), overage: overage)
    } else if let pools = HarnessQuotaPool.applyingClaudeRateLimit(rateLimit, to: base) {
      store(current, state: .loaded, pools: pools, updatedAt: now(), overage: current.overage)
    } else {
      return
    }
    schedules[.claude, default: Schedule()].updated = monotonicNow()
  }

  func applyRuntimeQuotaExceeded(
    kind: HarnessAgentKind,
    model: String?,
    hints: HarnessQuotaModelHints,
    detail: HarnessTurnQuotaExceeded,
    agyAdapterCommand: HarnessAdapterCommand?
  ) -> Bool {
    if kind == .agy {
      guard let adapter = agyAdapterCommand else { return false }
      let base = agyQuota(for: adapter) ?? .idle(.agy)
      let serial = issueSerial()
      let supportsProbe = HarnessAgyUsageCommand(adapterCommand: adapter) != nil
      guard
        let period = base.runtimeExceededTarget(
          detail, model: model, hints: hints, base: base.pools, at: now()),
        let patched = base.applyingRuntimeExceeded(
          detail, model: model, hints: hints, at: now(),
          manualRetrySerial: supportsProbe ? nil : serial)
      else { return false }
      let key = RefreshKey(
        kind: .agy, agyCommand: adapter.customAdapterCommand, adapter: adapter)
      confirm(
        patched, for: key, adapter: adapter, serial: serial, isManual: false,
        update: .limit(period, inferred: detail.poolId == nil))
      return true
    }
    let current = quota(for: kind)
    guard
      let patched = current.applyingRuntimeExceeded(detail, model: model, hints: hints, at: now())
    else {
      return false
    }
    store(current, state: .loaded, pools: patched.pools, updatedAt: now(), overage: patched.overage)
    schedules[kind, default: Schedule()].updated = monotonicNow()
    if patched.overage?.runtimeRejection != nil,
      patched.overage?.runtimeRejection != current.overage?.runtimeRejection
    {
      forceLiveRefreshAfterRuntimeRejection(kind)
    }
    return true
  }

  func clearManualLimit(_ retry: HarnessAgyManualRetry) {
    let adapter = retry.adapter
    let key = RefreshKey(
      kind: .agy, agyCommand: adapter.customAdapterCommand, adapter: adapter)
    let target = AgyTarget.resolved(adapter.target)
    guard let quota = agyUsageByTarget[target]?.confirmed
    else { return }
    let pools = quota.pools.compactMap { pool -> HarnessQuotaPool? in
      guard pool.id == retry.limit.poolId else { return pool }
      let cleared = pool.clearingManualLimit(retry.limit.serials)
      return cleared.hasAnyWindow ? cleared : nil
    }
    guard pools != quota.pools else { return }
    let result = HarnessCLIQuota(
      kind: .agy, state: pools.isEmpty ? .idle : .loaded, pools: pools,
      updatedAt: now(), isRefreshing: false, overage: quota.overage, isPartial: true)
    confirm(
      result, for: key, adapter: adapter, serial: issueSerial(), isManual: false,
      update: .cleared)
  }

  private func recordFailedRefresh(
    for key: RefreshKey, agyAdapterCommand: HarnessAdapterCommand? = nil, isManual: Bool
  ) {
    let kind = key.kind
    let uptime = monotonicNow()
    schedules[kind, default: Schedule()].failed = uptime
    if kind == .agy {
      let target = AgyTarget(command: key.agyCommand, adapter: agyAdapterCommand)
      agyUsageByTarget[target, default: AgyUsage()].schedule.failed = uptime
    }
    let current = quota(for: kind)
    if current.state != .loaded {
      store(
        current, state: .unavailable, pools: [], updatedAt: nil, overage: current.overage,
        isManual: isManual)
    }
    if isManual, kind == .agy || current.state == .loaded { onPolicyChange?(key, true) }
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
    var isManual = false
    var requestingWorkspaces: Set<UUID> = []

    init(operation: RefreshOperation) {
      self.operation = operation
    }

    var hasRequesters: Bool { isManual || !requestingWorkspaces.isEmpty }

    func join(isManual: Bool, workspaceId: UUID?) {
      self.isManual = self.isManual || isManual
      if let workspaceId { requestingWorkspaces.insert(workspaceId) }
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
