import Foundation

extension HarnessHub {
  func handleFallbackPolicyChange(_ reason: HarnessFallbackPolicyChangeReason) {
    guard !closing else { return }
    if case .adapterConfiguration(let changedKinds) = reason {
      for kind in changedKinds { invalidateAdapterConfiguration(for: kind) }
    }
    reevaluateRootExhaustedStopState()
    for session in sessionList where session.recoveryWait != nil {
      if case .modelOptions = reason, session.id == suppressingModelOptionsSessionId {
        continue
      }
      gateRecoveryWait(session, reason: reason)
    }
  }

  func reevaluateRootExhaustedStopState() {
    guard rootExhaustedStopBanner != nil || pendingAgyRetry?.source == .stopped,
      let launch = fallbackLaunchContext()
    else { return }
    if canRootResumeWithoutManualRetry(launch: launch) {
      if pendingAgyRetry?.source == .stopped { pendingAgyRetry = nil }
      dismissRootExhaustedStopBanner()
    }
  }

  func canRootResumeWithoutManualRetry(launch: HarnessFallbackLaunchContext) -> Bool {
    let root = rootSession
    let plan = sessionPlan(for: root, launch: launch)
    let chain = root.autoFallbackDisabled ? [] : plan.selectableChain
    let currentUsable =
      !plan.defersAgyConnection && evaluateCurrent(root, policy: plan.policy).isLaunchable
    return currentUsable
      || HarnessFallbackEvaluator.resolve(chain: chain, policy: plan.policy).selected != nil
  }

  private static func detectOpenedCandidate(
    in wait: inout HarnessSessionRecoveryWait,
    plan: HarnessSessionFallbackPlan,
    changes: RecoveryPolicyChangeSet,
    unconfirmedLimits: ActiveTurnBudget.ActiveUnidentifiedLimits
  ) -> Bool {
    let chain = plan.selectableChain
    let evaluations = HarnessFallbackEvaluator.resolve(chain: chain, policy: plan.policy)
      .evaluations
    var opened = false
    for (candidate, evaluation) in zip(chain, evaluations) {
      guard changes.evaluates(candidate.key) else { continue }
      guard evaluation.isLaunchable, unconfirmedLimits.reason(for: candidate.key) == nil else {
        wait.baselineUsable[candidate.key] = false
        wait.excludedUntilTimer.remove(candidate.key)
        continue
      }
      if changes.preservesSuppression(of: candidate.key),
        wait.excludedFromUsageProbeUntilTimer.contains(candidate.key)
      {
        continue
      }
      if changes.adapterChangedKinds.contains(candidate.kind) {
        wait.excludedUntilTimer.remove(candidate.key)
        opened = true
      } else if wait.baselineUsable[candidate.key] != true,
        !wait.excludedUntilTimer.contains(candidate.key)
      {
        opened = true
      }
    }
    return opened
  }

  func gateRecoveryWait(
    _ session: HarnessSession, reason: HarnessFallbackPolicyChangeReason
  ) {
    guard var wait = session.recoveryWait, !wait.isPausedForManualSwitch else { return }
    wait.releaseUsageSuppression(for: reason)
    var changes = RecoveryPolicyChangeSet(reason)
    if wait.isProbing || wait.pendingProbe != nil {
      if case .usage(_, isManual: false) = reason { return }
      if case .modelOptions(.claude) = reason,
        fallbackPlan(for: session)?.chain.contains(where: \.key.isClaudeDefault) != true
      {
        return
      }
      if wait.isProbing {
        if let deferred = wait.deferredPolicyChange { changes.formUnion(deferred) }
        wait.deferredPolicyChange = changes
      } else if case .policyChange(let pending) = wait.pendingProbe {
        changes.formUnion(pending)
        wait.pendingProbe = .policyChange(changes)
      }
      session.recoveryWait = wait
      return
    }
    session.recoveryWait = wait
    gateRecoveryWait(session, changes: changes)
  }

  func gateRecoveryWait(_ session: HarnessSession, changes: RecoveryPolicyChangeSet) {
    guard var wait = session.recoveryWait, !wait.isPausedForManualSwitch else { return }
    guard let plan = fallbackPlan(for: session) else {
      requestRecoveryProbe(session, changes: changes)
      return
    }
    let currentKeys = Set(plan.chain.map(\.key))
    wait.excludedUntilTimer.formIntersection(currentKeys)
    wait.excludedFromUsageProbeUntilTimer.formIntersection(currentKeys)
    let unconfirmed = activeUnidentifiedLimitReasons(in: wait.inProgressTurn, for: session)
    let opened = Self.detectOpenedCandidate(
      in: &wait, plan: plan, changes: changes, unconfirmedLimits: unconfirmed)
    var ledger = FallbackCycleLedger()
    let evaluations = HarnessFallbackEvaluator.resolve(chain: plan.chain, policy: plan.policy)
      .evaluations
    for (candidate, evaluation) in zip(plan.chain, evaluations) where evaluation.isLaunchable {
      if let reason = unconfirmed.reason(for: candidate.key) {
        ledger.unidentifiedReasons[candidate.key] = reason
      }
    }
    let detail = exhaustedDetail(
      of: session, plan: plan, ledger: ledger, reason: wait.reason,
      previous: wait.detail)
    session.recoveryWait = wait
    if opened || !detail.hasRecoverableQuotaCandidate {
      requestRecoveryProbe(session, changes: changes)
      return
    }
    wait.detail = detail
    var nextBaselineUsable = Self.recoveryBaseline(plan, unconfirmedLimits: unconfirmed).usable
    for candidate in plan.chain where !changes.evaluates(candidate.key) {
      nextBaselineUsable[candidate.key] = wait.baselineUsable[candidate.key]
    }
    for candidate in wait.excludedFromUsageProbeUntilTimer {
      nextBaselineUsable[candidate] = false
    }
    wait.baselineUsable = nextBaselineUsable
    let currentNow = now()
    let computed = recoveryServices.timing.nextProbeDate(
      recoveryDates: Self.recoveryDates(detail), backoffStep: max(0, wait.backoffStep - 1),
      isInitial: wait.backoffStep == 0, now: currentNow)
    let next =
      wait.cancelTimer == nil && wait.nextProbeAt <= currentNow
      ? computed : min(wait.nextProbeAt, computed)
    let reschedule = wait.cancelTimer == nil || next != wait.nextProbeAt
    wait.nextProbeAt = next
    session.recoveryWait = wait
    commitWaitingRecoveryEntryIfNeeded(session)
    if reschedule { scheduleRecoveryTimer(session) }
    notify(.sessionsChanged)
  }

  private func requestRecoveryProbe(
    _ session: HarnessSession, changes: RecoveryPolicyChangeSet
  ) {
    guard var wait = session.recoveryWait else { return }
    wait.cancelTimer?()
    wait.cancelTimer = nil
    wait.pendingProbe = .policyChange(changes)
    session.recoveryWait = wait
    session.reconcile()
  }
}
