import Foundation

extension HarnessUsageStore {
  enum RuntimeQuotaRecordOutcome: Equatable, Sendable {
    case recordedForModel
    case recordedOtherPool
    case notRecorded

    var wasRecorded: Bool { self != .notRecorded }
  }

  enum StandaloneSource {
    case configured(command: String?, cwd: String?)
    case connected(HarnessAdapterCommand)
  }

  private enum AgyRefreshSettlement {
    case proceed(RefreshKey)
    case joined(RunningRefresh, RefreshKey)
    case cancelled
  }

  private enum StandaloneFetchResult {
    case fetched(HarnessStandaloneQuotaResponse, connected: Bool, cwd: String?)
    case joined
    case cancelled
  }

  func run(
    key: RefreshKey, policy: RefreshPolicy, serial: UInt64,
    connection: HarnessACPConnection?, source: StandaloneSource
  ) async -> HarnessCLIQuota? {
    let kind = key.kind
    var activeKey = key
    defer {
      inFlight[serial] = nil
      if currentRefresh[activeKey]?.operation.serial == serial {
        currentRefresh[activeKey] = nil
        finishRefreshingIfIdle(kind)
      }
    }
    if let connection {
      let result = await Self.fetchLiveQuota(connection, timeout: configuration.liveQuotaTimeout)
      guard isCurrent(serial, key: activeKey) else { return nil }
      let manual = currentRefresh[activeKey]?.isManual == true
      switch result {
      case .success(let status):
        applyACPQuotaStatus(status, for: kind, isManual: manual)
        return quota(for: kind)
      case .failure(let error):
        guard canFallBackToStandalone(kind: kind, policy: policy, error: error) else {
          recordFailedRefresh(for: activeKey, isManual: manual)
          return nil
        }
        beginProbe(kind)
      }
    }
    switch await fetchStandalone(kind: kind, activeKey: &activeKey, serial: serial, source: source)
    {
    case .fetched(let response, let connected, let configuredCwd):
      endProbe(kind)
      guard isCurrent(serial, key: activeKey) else { return nil }
      return applyStandaloneOutcome(
        response, for: activeKey, isManual: currentRefresh[activeKey]?.isManual == true,
        refreshSerial: serial, connected: connected, cwd: configuredCwd)
    case .joined:
      return agyUsageByTarget[activeKey.target]?.confirmed
    case .cancelled:
      return nil
    }
  }

  private func fetchStandalone(
    kind: HarnessAgentKind, activeKey: inout RefreshKey, serial: UInt64, source: StandaloneSource
  ) async -> StandaloneFetchResult {
    switch source {
    case .connected(let connectedAgy):
      let usage = HarnessAgyUsageCommand(adapterCommand: connectedAgy)
      let outcome: HarnessUsageFetchOutcome =
        if let usage { await provider.fetchAgyQuota(usage) } else { .notQueried }
      return .fetched(
        .init(outcome: outcome, adapterCommand: connectedAgy), connected: true, cwd: nil)
    case .configured(let customAdapterCommand, let cwd):
      if kind == .agy {
        switch await settleAgyRefresh(
          activeKey, command: customAdapterCommand, cwd: cwd, serial: serial)
        {
        case .proceed(let settledKey):
          activeKey = settledKey
        case .joined(let existing, let settledKey):
          activeKey = settledKey
          endProbe(kind)
          await existing.wait()
          return .joined
        case .cancelled:
          endProbe(kind)
          return .cancelled
        }
      }
      let response = await provider.fetchStandaloneQuota(
        for: kind, customAdapterCommand: customAdapterCommand)
      return .fetched(response, connected: false, cwd: cwd)
    }
  }

  private func settleAgyRefresh(
    _ key: RefreshKey, command: String?, cwd: String?, serial: UInt64
  ) async -> AgyRefreshSettlement {
    let settling = Task.detached { [settleShellPATH] in settleShellPATH() }
    guard (try? await HarnessTaskWait.value(of: settling)) != nil,
      isCurrent(serial, key: key)
    else {
      return .cancelled
    }
    let settledKey = RefreshKey(
      kind: .agy, agyCommand: command,
      adapter: resolvedConfiguredAgyAdapter(command: command, cwd: cwd))
    guard settledKey != key else { return .proceed(key) }
    guard let mine = currentRefresh.removeValue(forKey: key), mine.operation.serial == serial else {
      return .cancelled
    }
    let attemptTime = agyAttempts.removeValue(forKey: key.target) ?? monotonicNow()
    if let existing = currentRefresh[settledKey] {
      existing.mergeRequesters(from: mine)
      agyAttempts[settledKey.target] = agyAttempts[settledKey.target] ?? attemptTime
      return .joined(existing, settledKey)
    }
    currentRefresh[settledKey] = mine
    agyAttempts[settledKey.target] = monotonicNow()
    return .proceed(settledKey)
  }

  func applyStandaloneOutcome(
    _ response: HarnessStandaloneQuotaResponse, for key: RefreshKey, isManual: Bool,
    refreshSerial: UInt64, connected: Bool = false, cwd: String? = nil
  ) -> HarnessCLIQuota? {
    let result = confirmedQuota(from: response.outcome, for: key.kind)
    let scopedAdapter =
      connected
      ? response.adapterCommand
      : response.adapterCommand.map { adapter in cwd.map { adapter.inDirectory($0) } ?? adapter }
    let resolvedKey =
      key.kind == .agy
      ? RefreshKey(kind: .agy, agyCommand: key.agyCommand, adapter: scopedAdapter)
      : key
    if key.kind == .agy {
      guard
        connected
          || scopedAdapter.hasSameTarget(
            as: resolvedConfiguredAgyAdapter(command: key.agyCommand, cwd: cwd))
      else { return result }
      let target = resolvedKey.target
      if target != key.target { agyAttempts[target] = monotonicNow() }
      if let latest = agyUsageByTarget[target]?.latestQuerySerial, latest > refreshSerial {
        return result
      }
      if response.outcome == .notQueried {
        agyUsageByTarget[target, default: AgyUsage()].schedule.recordNotQueried(at: monotonicNow())
        if isManual { onPolicyChange?(resolvedKey, true) }
        return result
      }
    }
    guard let result else {
      recordFailedRefresh(
        for: resolvedKey, agyAdapterCommand: scopedAdapter, isManual: isManual)
      return nil
    }
    confirm(
      result, for: resolvedKey, adapter: scopedAdapter, serial: refreshSerial,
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
    if key.kind == .agy {
      let target = AgyTarget(command: key.agyCommand, adapter: adapter)
      var usage = agyUsageByTarget[target] ?? AgyUsage()
      let previous = usage.confirmed
      result = usage.apply(incoming, update: update, serial: serial, uptime: uptime)
      agyUsageByTarget[target] = usage
      let targetChanged =
        previous?.state != result.state || previous?.pools != result.pools
        || previous?.overage != result.overage || previous?.isPartial != result.isPartial
      if targetChanged { notifyChangeObservers(.agy) }
      if isManual || targetChanged { onPolicyChange?(key, isManual) }
      return
    }
    if case .query = update {
      schedules[key.kind, default: Schedule()].recordConfirmed(updated: updated, at: uptime)
    }
    store(
      quota(for: key.kind), state: result.state, pools: result.pools, updatedAt: result.updatedAt,
      overage: result.overage, isManual: isManual, isPartial: result.isPartial)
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
    if kind == .agy {
      guard let adapter else { return }
      let manual = HarnessAgyUsageCommand(adapterCommand: adapter) == nil
      let result = HarnessQuotaNormalizationResult(
        acpStatus: status, kind: kind,
        nextManualRetrySerial: manual ? { self.issueSerial() } : nil)
      let key = RefreshKey(
        kind: kind, agyCommand: adapter.customAdapterCommand, adapter: adapter)
      let quota = HarnessCLIQuota(
        kind: kind, state: result.hasQuota ? .loaded : .unavailable, pools: result.pools,
        updatedAt: result.hasQuota ? now() : nil, isRefreshing: false, overage: result.overage)
      confirm(
        quota, for: key, adapter: adapter, serial: issueSerial(), isManual: isManual,
        update: .status)
      return
    }
    let result = HarnessQuotaNormalizationResult(acpStatus: status, kind: kind)
    let current = quota(for: kind)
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

  @discardableResult
  func applyRuntimeQuotaExceeded(
    kind: HarnessAgentKind,
    model: String?,
    hints: HarnessQuotaModelHints,
    detail: HarnessTurnQuotaExceeded,
    agyAdapterCommand: HarnessAdapterCommand?
  ) -> RuntimeQuotaRecordOutcome {
    if kind == .agy {
      guard let adapter = agyAdapterCommand else { return .notRecorded }
      let now = self.now()
      let base = agyQuota(for: adapter) ?? .idle(.agy)
      let serial = issueSerial()
      let supportsProbe = HarnessAgyUsageCommand(adapterCommand: adapter) != nil
      guard
        let period = base.runtimeExceededTarget(
          detail, model: model, hints: hints, base: base.pools, at: now),
        let patched = base.applyingRuntimeExceeded(
          detail, model: model, hints: hints, at: now,
          manualRetrySerial: supportsProbe ? nil : serial)
      else { return .notRecorded }
      let key = RefreshKey(
        kind: .agy, agyCommand: adapter.customAdapterCommand, adapter: adapter)
      confirm(
        patched, for: key, adapter: adapter, serial: serial, isManual: false,
        update: .limit(period, inferred: detail.poolId == nil))
      let confirmed = agyQuota(for: adapter) ?? patched
      let probe = HarnessQuotaPool(
        id: period.poolId, label: period.label, fiveHour: nil, weekly: nil,
        isInferredID: period.isInferredID)
      let recordedPoolId =
        confirmed.pools.matching(probe).map { confirmed.pools[$0].id }
        ?? period.poolId
      let appliesToModel = confirmed.applicablePools(forModel: model, hints: hints, at: now)
        .contains { $0.id == recordedPoolId && $0.isExhausted }
      return appliesToModel ? .recordedForModel : .recordedOtherPool
    }
    let current = quota(for: kind)
    guard
      let patched = current.applyingRuntimeExceeded(detail, model: model, hints: hints, at: now())
    else {
      return .notRecorded
    }
    store(current, state: .loaded, pools: patched.pools, updatedAt: now(), overage: patched.overage)
    schedules[kind, default: Schedule()].updated = monotonicNow()
    if patched.overage?.runtimeRejection != nil,
      patched.overage?.runtimeRejection != current.overage?.runtimeRejection
    {
      forceLiveRefreshAfterRuntimeRejection(kind)
    }
    return .recordedForModel
  }

  func clearManualLimit(_ retry: HarnessAgyManualRetry, completedModel: String?) {
    let adapter = retry.adapter
    let key = RefreshKey(
      kind: .agy, agyCommand: adapter.customAdapterCommand, adapter: adapter)
    let target = AgyTarget.resolved(adapter.target)
    guard let quota = agyUsageByTarget[target]?.confirmed else { return }
    let allowedPoolIds = retry.allowedClearPoolIds(in: quota, completedModel: completedModel)
    guard !allowedPoolIds.isEmpty else { return }
    let pools = quota.pools.compactMap { pool -> HarnessQuotaPool? in
      guard allowedPoolIds.contains(pool.id) else { return pool }
      var updated = pool
      for entry in retry.limit.pools where entry.matchesPool(pool) {
        updated = updated.clearingManualLimit(entry.serials)
      }
      return updated.hasAnyWindow ? updated : nil
    }
    guard pools != quota.pools else { return }
    let result = HarnessCLIQuota(
      kind: .agy, state: pools.isEmpty ? .idle : .loaded, pools: pools,
      updatedAt: now(), isRefreshing: false, overage: quota.overage,
      isPartial: quota.isPartial || pools.count < quota.pools.count)
    confirm(
      result, for: key, adapter: adapter, serial: issueSerial(), isManual: false,
      update: .cleared)
  }

  private func recordFailedRefresh(
    for key: RefreshKey, agyAdapterCommand: HarnessAdapterCommand? = nil, isManual: Bool
  ) {
    let kind = key.kind
    let uptime = monotonicNow()
    if kind == .agy {
      let target = AgyTarget(command: key.agyCommand, adapter: agyAdapterCommand)
      var usage = agyUsageByTarget[target] ?? AgyUsage()
      let changedDisplay = usage.confirmed == nil && usage.schedule.failed == nil
      usage.schedule.failed = uptime
      agyUsageByTarget[target] = usage
      if changedDisplay { notifyChangeObservers(.agy) }
      if isManual { onPolicyChange?(key, true) }
      return
    }
    schedules[kind, default: Schedule()].failed = uptime
    let current = quota(for: kind)
    if current.state != .loaded {
      store(
        current, state: .unavailable, pools: [], updatedAt: nil, overage: current.overage,
        isManual: isManual)
    }
    if isManual, current.state == .loaded { onPolicyChange?(key, true) }
  }
}
