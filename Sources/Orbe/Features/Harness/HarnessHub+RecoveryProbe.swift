import Foundation

extension HarnessHub {
  func processRecoveryProbe(for session: HarnessSession) async {
    guard var wait = session.recoveryWait, let trigger = wait.pendingProbe,
      !wait.isPausedForManualSwitch, !wait.isProbing
    else { return }
    let generation = wait.generation
    wait.pendingProbe = nil
    wait.isProbing = true
    session.recoveryWait = wait
    var interrupted = false
    defer { finishRecoveryProbe(session, generation: generation, interrupted: interrupted) }
    session.fallbackCycle = FallbackCycleLedger()
    switch trigger {
    case .timer:
      session.recoveryWait?.baselineUsable.removeAll()
      session.recoveryWait?.excludedUntilTimer.removeAll()
      session.recoveryWait?.excludedFromUsageProbeUntilTimer.removeAll()
      let kinds = Array(Set(wait.detail.candidates.map(\.kind))).sorted {
        $0.rawValue < $1.rawValue
      }
      await refreshUsageCancellably(session, kinds: kinds)
      guard isRecoveryWaitCurrent(session, generation: generation) else { return }
      session.recoveryWait?.activeProbeCanceller = nil
    case .policyChange(let changes):
      let suppressedCandidates = wait.excludedFromUsageProbeUntilTimer.filter {
        changes.preservesSuppression(of: $0)
      }
      session.fallbackCycle.triedCandidates.formUnion(wait.excludedUntilTimer)
      session.fallbackCycle.triedCandidates.formUnion(suppressedCandidates)
    }

    let cycle = HarnessAutoFallbackCycle(
      reason: wait.reason, budget: wait.inProgressTurn, allowedCurrent: nil,
      initialModelRevision: session.currentModelRevision,
      recovery: .init(generation: generation, previous: wait.detail))
    let run = await runAutoFallbackCycle(
      session, cycle, isValid: { isRecoveryWaitCurrent(session, generation: generation) })
    guard isRecoveryWaitCurrent(session, generation: generation) else { return }
    switch run {
    case .aborted:
      interrupted = true
    case .switched:
      resumeFromRecoveryWait(session, continuation: .switched)
    case .stayCurrent, .unavailable:
      let unavailable =
        session.kind == .agy
        && fallbackPlan(for: session)?.policy.quotasByKind[.agy]?.state == .unavailable
      resumeFromRecoveryWait(session, continuation: unavailable ? .unconfirmed : .recovered)
    case .exhausted(let detail):
      if detail.hasRecoverableQuotaCandidate {
        rescheduleRecoveryWait(session, detail: detail, trigger: trigger)
      } else if session.recoveryWait?.deferredPolicyChange != nil {
        interrupted = true
      } else {
        stopRecoveryWaitExhausted(session, detail: detail)
      }
    }
  }

  func excludeUnconfirmedLimits(_ budget: ActiveTurnBudget, for session: HarnessSession) {
    guard !budget.unidentifiedLimits.isEmpty else { return }
    let current =
      session.connection?.kind == .agy
      ? session.connection?.adapterCommand
      : recoveryServices.agyAdapterCommand?()?.inDirectory(cwd)
    for (target, limit) in budget.unidentifiedLimits where current.hasSameTarget(as: target.adapter)
    {
      let key = HarnessFallbackCandidateKey(kind: .agy, model: target.model)
      let confirmed = recoveryServices.agyQueryProgress(target.adapter, target.model).recovered
      if let reason = limit.exclusion(at: now(), confirmed: confirmed) {
        session.fallbackCycle.triedCandidates.insert(key)
        session.fallbackCycle.failureReasons[key] = reason
      } else {
        session.recoveryWait?.inProgressTurn?.unidentifiedLimits[target] = nil
      }
    }
  }

  private func refreshUsageCancellably(
    _ session: HarnessSession, kinds: [HarnessAgentKind]
  ) async {
    let refresh = recoveryServices.refreshUsage
    await withCheckedContinuation { continuation in
      let once = HarnessResumeOnce(continuation)
      session.recoveryWait?.activeProbeCanceller = { once.resume() }
      Task { @MainActor in
        await refresh(kinds)
        once.resume()
      }
    }
  }

  private func isRecoveryWaitCurrent(_ session: HarnessSession, generation: UInt64) -> Bool {
    !closing && !session.stopped && session.recoveryWait?.generation == generation
  }

  private func finishRecoveryProbe(
    _ session: HarnessSession, generation: UInt64, interrupted: Bool
  ) {
    guard var wait = session.recoveryWait, wait.generation == generation else { return }
    wait.isProbing = false
    wait.usageSuppressionReleasedDuringProbe.removeAll()
    let deferred = wait.deferredPolicyChange
    wait.deferredPolicyChange = nil
    if interrupted, let deferred {
      wait.baselineUsable.removeAll()
      let changed = deferred.adapterChangedKinds
      wait.excludedUntilTimer = wait.excludedUntilTimer
        .union(session.fallbackCycle.switchFailedCandidates)
        .filter { !changed.contains($0.kind) }
      let failures = session.fallbackCycle.failureReasons.filter { !changed.contains($0.key.kind) }
      wait.detail = wait.detail.updatingFailures(
        failures, chain: fallbackPlan(for: session)?.chain ?? [])
    }
    session.recoveryWait = wait
    if let deferred {
      gateRecoveryWait(session, changes: deferred)
    }
  }

  private func resumeFromRecoveryWait(
    _ session: HarnessSession, continuation: HarnessMessages.AutoFallbackContinuation
  ) {
    guard let wait = releaseRecoveryWait(session) else { return }
    if let budget = wait.inProgressTurn {
      session.pendingTurnContinuation = (budget, continuation)
    } else {
      session.markInputForRecovery(continuation)
    }
    notify(.sessionsChanged)
  }

  private func rescheduleRecoveryWait(
    _ session: HarnessSession, detail: HarnessFallbackExhaustedDetail,
    trigger: RecoveryProbeTrigger
  ) {
    guard var wait = session.recoveryWait, let plan = fallbackPlan(for: session) else {
      return
    }
    var baseline = Self.recoveryBaseline(plan)
    let changed: Set<HarnessAgentKind>
    switch trigger {
    case .timer:
      wait.backoffStep += 1
      changed = []
    case .policyChange(let changes):
      changed = changes.adapterChangedKinds
      if changes.hasUsageTrigger {
        for candidate in plan.chain
        where session.fallbackCycle.isRuntimeExceeded(candidate)
          && !wait.usageSuppressionReleasedDuringProbe.contains(candidate.kind)
        {
          wait.excludedFromUsageProbeUntilTimer.insert(candidate.key)
        }
      }
    }
    let retained = wait.excludedUntilTimer.filter { !changed.contains($0.kind) }
    wait.excludedUntilTimer = retained.union(session.fallbackCycle.switchFailedCandidates)
      .intersection(baseline.launchable)
    let currentKeys = Set(plan.chain.map(\.key))
    wait.excludedFromUsageProbeUntilTimer.formIntersection(currentKeys)
    for key in baseline.launchable where !wait.excludedUntilTimer.contains(key) {
      baseline.usable[key] = false
    }
    wait.detail = detail
    wait.baselineUsable = baseline.usable
    wait.nextProbeAt = recoveryServices.timing.nextProbeDate(
      recoveryDates: Self.recoveryDates(detail), backoffStep: max(0, wait.backoffStep - 1),
      isInitial: wait.backoffStep == 0, now: now())
    session.recoveryWait = wait
    session.fallbackCycle = FallbackCycleLedger()
    scheduleRecoveryTimer(session)
    notify(.sessionsChanged)
  }

  private func stopRecoveryWaitExhausted(
    _ session: HarnessSession, detail: HarnessFallbackExhaustedDetail
  ) {
    guard let wait = releaseRecoveryWait(session, preserveVerifiedChoices: true) else { return }
    defer { pruneVerifiedModelChoicesIfInactive() }
    guard wait.inProgressTurn != nil else {
      stopUndeliveredExhausted(session, detail: detail)
      return
    }
    session.activityStartedAt = nil
    onSessionTurnEnded(
      session,
      result: .failed(
        HarnessTurnFailure(
          message: HarnessMessages.fallbackExhaustedStopReason,
          kind: .fallbackExhausted(detail))))
    notify(.sessionsChanged)
  }

  func handleFallbackPolicyChange(_ reason: HarnessFallbackPolicyChangeReason) {
    guard !closing else { return }
    if case .adapterConfiguration(let changedKinds) = reason {
      for kind in changedKinds { invalidateAdapterConfiguration(for: kind) }
    }
    reevaluateRootExhaustedStopBanner()
    for session in sessionList where session.recoveryWait != nil {
      if case .modelOptions = reason, session.id == suppressingModelOptionsSessionId {
        continue
      }
      gateRecoveryWait(session, reason: reason)
    }
  }

  private func reevaluateRootExhaustedStopBanner() {
    guard rootExhaustedStopBanner != nil, let launch = fallbackLaunchContext() else {
      return
    }
    let root = rootSession
    let plan = sessionPlan(for: root, launch: launch)
    let chain = root.autoFallbackDisabled ? [] : plan.selectableChain
    let currentUsable = evaluateCurrent(root, policy: plan.policy).isLaunchable
    if currentUsable
      || HarnessFallbackEvaluator.resolve(chain: chain, policy: plan.policy).selected != nil
    {
      dismissRootExhaustedStopBanner()
    }
  }

  private static func detectOpenedCandidate(
    in wait: inout HarnessSessionRecoveryWait,
    plan: HarnessSessionFallbackPlan,
    changes: RecoveryPolicyChangeSet
  ) -> Bool {
    let chain = plan.selectableChain
    let evaluations = HarnessFallbackEvaluator.resolve(chain: chain, policy: plan.policy)
      .evaluations
    var opened = false
    for (candidate, evaluation) in zip(chain, evaluations) {
      guard changes.evaluates(candidate.key) else { continue }
      guard evaluation.isLaunchable else {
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

  private func gateRecoveryWait(_ session: HarnessSession, changes: RecoveryPolicyChangeSet) {
    guard var wait = session.recoveryWait, !wait.isPausedForManualSwitch else { return }
    guard let plan = fallbackPlan(for: session) else {
      requestRecoveryProbe(session, changes: changes)
      return
    }
    let currentKeys = Set(plan.chain.map(\.key))
    wait.excludedUntilTimer.formIntersection(currentKeys)
    wait.excludedFromUsageProbeUntilTimer.formIntersection(currentKeys)
    let opened = Self.detectOpenedCandidate(in: &wait, plan: plan, changes: changes)
    let detail = exhaustedDetail(
      of: session, plan: plan, ledger: FallbackCycleLedger(), reason: wait.reason,
      previous: wait.detail)
    session.recoveryWait = wait
    if opened || !detail.hasRecoverableQuotaCandidate {
      requestRecoveryProbe(session, changes: changes)
      return
    }
    wait.detail = detail
    var nextBaselineUsable = Self.recoveryBaseline(plan).usable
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

private extension HarnessFallbackExhaustedDetail {
  func updatingFailures(
    _ failures: [HarnessFallbackCandidateKey: HarnessFallbackExhaustedCandidateReason],
    chain: [HarnessFallbackCandidate]
  ) -> Self {
    var remaining = failures
    var updated = candidates.map { item in
      guard let model = item.model,
        let reason = remaining.removeValue(forKey: .init(kind: item.kind, model: model))
      else { return item }
      return HarnessFallbackExhaustedCandidate(kind: item.kind, model: model, reason: reason)
    }
    func appendFailure(_ key: HarnessFallbackCandidateKey) {
      guard let reason = remaining.removeValue(forKey: key) else { return }
      updated.append(.init(kind: key.kind, model: key.model, reason: reason))
    }
    for candidate in chain { appendFailure(candidate.key) }
    for key in remaining.keys.sorted(by: {
      ($0.kind.rawValue, $0.model) < ($1.kind.rawValue, $1.model)
    }) {
      appendFailure(key)
    }
    return Self(candidates: updated)
  }
}

@MainActor
private final class HarnessResumeOnce {
  private var continuation: CheckedContinuation<Void, Never>?

  init(_ continuation: CheckedContinuation<Void, Never>) {
    self.continuation = continuation
  }

  func resume() {
    guard let continuation else { return }
    self.continuation = nil
    continuation.resume()
  }
}
