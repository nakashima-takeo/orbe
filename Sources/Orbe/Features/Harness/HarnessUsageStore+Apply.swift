import Foundation

extension HarnessUsageStore {
  func run(route: Route, kind: HarnessAgentKind, policy: RefreshPolicy, serial: UInt64)
    async
  {
    defer {
      inFlight[serial] = nil
      if currentRefresh[kind]?.serial == serial {
        currentRefresh[kind] = nil
        if !isTerminating { finishRefreshing(kind) }
      }
    }
    switch route {
    case .live(let conn):
      let result = await Self.fetchLiveQuota(conn, timeout: configuration.liveQuotaTimeout)
      guard isCurrent(serial, kind: kind) else { return }
      switch result {
      case .success(let status):
        applyACPQuotaStatus(status, for: kind, isManual: currentRefresh[kind]?.isManual == true)
      case .failure(let error):
        guard canFallBackToStandalone(kind: kind, policy: policy, error: error) else {
          recordFailedRefresh(for: kind)
          return
        }
        beginProbe(kind)
        await runStandalone(kind: kind, customAdapterCommand: customAdapterCommandProvider(kind))
      }
    case .standalone(let customAdapterCommand):
      await runStandalone(kind: kind, customAdapterCommand: customAdapterCommand)
    }
  }

  @discardableResult
  func runStandalone(kind: HarnessAgentKind, customAdapterCommand: String?) async -> Bool {
    let outcome = await provider.fetchStandaloneQuota(
      for: kind, customAdapterCommand: customAdapterCommand)
    endProbe(kind)
    guard !Task.isCancelled, !isTerminating else { return false }
    let isManual = currentRefresh[kind]?.isManual == true
    switch outcome {
    case .loaded(let pools, let overage):
      let current = quota(for: kind)
      store(
        current, state: .loaded, pools: pools, updatedAt: now(), overage: overage,
        isManual: isManual)
      schedule.recordConfirmed(kind, updated: true, at: monotonicNow())
      return true
    case .unavailable:
      store(
        quota(for: kind), state: .unavailable, pools: [], updatedAt: nil, overage: nil,
        isManual: isManual)
      schedule.recordConfirmed(kind, updated: false, at: monotonicNow())
      return false
    case .failed:
      recordFailedRefresh(for: kind)
      return false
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

  private func isCurrent(_ serial: UInt64, kind: HarnessAgentKind) -> Bool {
    !isTerminating && !Task.isCancelled && currentRefresh[kind]?.serial == serial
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
    schedule.recordConfirmed(kind, updated: result.hasQuota, at: monotonicNow())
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
    schedule.recordUpdated(.claude, at: monotonicNow())
  }

  func applyRuntimeQuotaExceeded(
    kind: HarnessAgentKind,
    model: String?,
    hints: HarnessQuotaModelHints,
    detail: HarnessTurnQuotaExceeded
  ) -> Bool {
    let current = quota(for: kind)
    guard
      let patched = current.applyingRuntimeExceeded(detail, model: model, hints: hints, at: now())
    else {
      return false
    }
    store(current, state: .loaded, pools: patched.pools, updatedAt: now(), overage: patched.overage)
    schedule.recordUpdated(kind, at: monotonicNow())
    if patched.overage?.runtimeRejection != nil,
      patched.overage?.runtimeRejection != current.overage?.runtimeRejection
    {
      forceLiveRefreshAfterRuntimeRejection(kind)
    }
    return true
  }

  private func recordFailedRefresh(for kind: HarnessAgentKind) {
    let current = quota(for: kind)
    let isManual = currentRefresh[kind]?.isManual == true
    if current.state != .loaded {
      store(
        current, state: .unavailable, pools: [], updatedAt: nil, overage: current.overage,
        isManual: isManual)
    } else if isManual {
      onPolicyChange?(kind, true)
    }
    schedule.recordFailed(kind, at: monotonicNow())
  }
}
