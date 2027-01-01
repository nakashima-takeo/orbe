import Foundation

extension HarnessUsageStore {
  func run(
    key: RefreshKey, policy: RefreshPolicy, serial: UInt64,
    connection: HarnessACPConnection?, customAdapterCommand: String?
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
    let response = await provider.fetchStandaloneQuota(
      for: kind, customAdapterCommand: customAdapterCommand)
    endProbe(kind)
    guard isCurrent(serial, key: key) else { return nil }
    return applyStandaloneOutcome(
      response, for: key, isManual: currentRefresh[key]?.isManual == true, refreshSerial: serial)
  }

  func applyStandaloneOutcome(
    _ response: HarnessStandaloneQuotaResponse, for key: RefreshKey, isManual: Bool,
    refreshSerial: UInt64? = nil
  ) -> HarnessCLIQuota? {
    let kind = key.kind
    if kind == .agy,
      !response.adapterCommand.hasSameTarget(as: agyAdapterCommandProvider(key.agyCommand))
    {
      return confirmedQuota(from: response.outcome, for: kind)
    }
    let uptime = monotonicNow()
    guard let result = confirmedQuota(from: response.outcome, for: kind) else {
      recordFailedRefresh(
        for: key, agyAdapterCommand: response.adapterCommand, isManual: isManual)
      return nil
    }
    let updated = result.state == .loaded
    schedules[kind, default: Schedule()].recordConfirmed(updated: updated, at: uptime)
    let previous = agyUsageByCommand[key.agyCommand]
    if kind == .agy {
      updateAgyUsage(for: key, adapterCommand: response.adapterCommand) {
        if let refreshSerial { $0.lastRefreshSerial = refreshSerial }
        $0.confirmed = result
        $0.schedule.recordConfirmed(updated: updated, at: uptime)
      }
    }
    store(
      quota(for: kind), state: result.state, pools: result.pools, updatedAt: result.updatedAt,
      overage: result.overage, isManual: isManual)
    if kind == .agy,
      isManual || previous?.adapterCommand.hasSameTarget(as: response.adapterCommand) != true
        || previous?.confirmed?.state != result.state
        || previous?.confirmed?.pools != result.pools
        || previous?.confirmed?.overage != result.overage
    {
      onPolicyChange?(key, isManual)
    }
    return result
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
    case .failed: nil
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
    _ status: HarnessACPQuotaStatus, for kind: HarnessAgentKind, isManual: Bool = false
  ) {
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

  func applyRuntimeQuotaExceeded(
    kind: HarnessAgentKind,
    model: String?,
    hints: HarnessQuotaModelHints,
    detail: HarnessTurnQuotaExceeded,
    agyAdapterCommand: HarnessAdapterCommand?
  ) -> Bool {
    if kind == .agy {
      guard let adapter = agyAdapterCommand else { return false }
      let command = adapter.customAdapterCommand
      let known = agyUsageByCommand[command]
      let base = known?.adapterCommand.hasSameTarget(as: adapter) == true ? known?.confirmed : nil
      guard
        let patched = (base ?? .idle(.agy)).applyingRuntimeExceeded(
          detail, model: model, hints: hints, at: now())
      else { return false }
      let outcome = HarnessUsageFetchOutcome.loaded(pools: patched.pools, overage: patched.overage)
      return applyStandaloneOutcome(
        .init(outcome: outcome, adapterCommand: adapter),
        for: RefreshKey(kind: .agy, agyCommand: command), isManual: false) != nil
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

  private func recordFailedRefresh(
    for key: RefreshKey, agyAdapterCommand: HarnessAdapterCommand? = nil, isManual: Bool
  ) {
    let kind = key.kind
    let uptime = monotonicNow()
    schedules[kind, default: Schedule()].failed = uptime
    if kind == .agy {
      updateAgyUsage(for: key, adapterCommand: agyAdapterCommand) { $0.schedule.failed = uptime }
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
    var agyAdapterCommand: HarnessAdapterCommand?
    var isManual = false
    var requestingWorkspaces: Set<UUID> = []

    init(operation: RefreshOperation, agyAdapterCommand: HarnessAdapterCommand?) {
      self.operation = operation
      self.agyAdapterCommand = agyAdapterCommand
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
