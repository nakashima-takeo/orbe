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
    let suppressedCandidates: Set<HarnessFallbackCandidateKey>
    switch trigger {
    case .timer:
      suppressedCandidates = []
      session.recoveryWait?.baselineUsable.removeAll()
      session.recoveryWait?.excludedUntilTimer.removeAll()
      session.recoveryWait?.excludedFromUsageProbeUntilTimer.removeAll()
      let kinds = Array(Set(wait.detail.candidates.map(\.kind))).sorted {
        $0.rawValue < $1.rawValue
      }
      guard await refreshUsageCancellably(session, kinds: kinds),
        isRecoveryWaitCurrent(session, generation: generation)
      else { return }
      session.recoveryWait?.activeProbeCanceller = nil
    case .policyChange(let changes):
      suppressedCandidates = wait.excludedFromUsageProbeUntilTimer.filter {
        changes.preservesSuppression(of: $0)
      }
      session.fallbackCycle.triedCandidates.formUnion(wait.excludedUntilTimer)
      session.fallbackCycle.triedCandidates.formUnion(suppressedCandidates)
    }

    let cycle = HarnessAutoFallbackCycle(
      reason: wait.reason, budget: wait.inProgressTurn, allowCurrent: false,
      recovery: .init(generation: generation, previous: wait.detail))
    let run = await runAutoFallbackCycle(
      session, cycle, isValid: { isRecoveryWaitCurrent(session, generation: generation) })
    guard isRecoveryWaitCurrent(session, generation: generation) else { return }
    switch run {
    case .aborted:
      interrupted = true
    case .switched(let continuation):
      resumeFromRecoveryWait(session, continuation: continuation)
    case .stayCurrent, .unavailable:
      resumeFromRecoveryWait(session, continuation: .recovered)
    case .exhausted(let detail):
      if detail.hasRecoverableQuotaCandidate {
        rescheduleRecoveryWait(
          session, detail: detail, trigger: trigger, suppressedCandidates: suppressedCandidates)
      } else {
        stopRecoveryWaitExhausted(session, detail: detail)
      }
    }
  }

  private func refreshUsageCancellably(
    _ session: HarnessSession, kinds: [HarnessAgentKind]
  ) async -> Bool {
    let refresh = recoveryServices.refreshUsage
    return await withCheckedContinuation { continuation in
      let once = HarnessResumeOnce(continuation)
      session.recoveryWait?.activeProbeCanceller = { once.resume(returning: false) }
      Task { @MainActor in
        await refresh(kinds)
        once.resume(returning: true)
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
    if interrupted, let deferred, !deferred.adapterChangedKinds.isEmpty {
      wait.baselineUsable.removeAll()
      let failures = session.fallbackCycle.failureReasons.filter {
        !deferred.adapterChangedKinds.contains($0.key.kind)
      }
      wait.excludedUntilTimer = Set(
        failures.compactMap { candidate, reason in
          if case .switchFailed = reason { return candidate }
          return nil
        })
      wait.detail = HarnessFallbackExhaustedDetail(
        candidates: wait.detail.candidates.map { item in
          guard let model = item.model,
            let reason = failures[HarnessFallbackCandidateKey(kind: item.kind, model: model)]
          else { return item }
          return HarnessFallbackExhaustedCandidate(kind: item.kind, model: model, reason: reason)
        })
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
    } else if session.process == .ready, let index = session.inbox.firstIndex(where: \.startsTurn) {
      session.inbox[index].recoveredConnectionToken = session.connectionToken
    }
    notify(.sessionsChanged)
  }

  private func rescheduleRecoveryWait(
    _ session: HarnessSession, detail: HarnessFallbackExhaustedDetail,
    trigger: RecoveryProbeTrigger,
    suppressedCandidates: Set<HarnessFallbackCandidateKey>
  ) {
    guard var wait = session.recoveryWait, let plan = fallbackPlan(for: session) else {
      return
    }
    var baseline = Self.recoveryBaseline(chain: plan.chain, policy: plan.policy)
    if trigger == .timer { wait.backoffStep += 1 }
    for candidate in plan.chain {
      let unconfirmed = session.fallbackCycle.isRuntimeExceeded(candidate)
      guard
        unconfirmed || wait.excludedFromUsageProbeUntilTimer.contains(candidate.key)
          || suppressedCandidates.contains(candidate.key)
      else { continue }
      baseline.usable[candidate.key] = false
      baseline.launchable.remove(candidate.key)
      if unconfirmed, case .policyChange(let changes) = trigger, changes.hasUsageTrigger,
        !wait.usageSuppressionReleasedDuringProbe.contains(candidate.kind)
      {
        wait.excludedFromUsageProbeUntilTimer.insert(candidate.key)
      }
    }
    wait.detail = detail
    wait.baselineUsable = baseline.usable
    wait.excludedUntilTimer = baseline.launchable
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
    let chain = fallbackPlan(for: root)?.chain ?? []
    let currentUsable = evaluateCurrent(root, policy: launch.policy).isLaunchable
    if currentUsable
      || HarnessFallbackEvaluator.resolve(chain: chain, policy: launch.policy).selected != nil
    {
      dismissRootExhaustedStopBanner()
    }
  }

  private static func detectOpenedCandidate(
    in wait: inout HarnessSessionRecoveryWait,
    plan: HarnessSessionFallbackPlan,
    changes: RecoveryPolicyChangeSet
  ) -> Bool {
    let evaluations = HarnessFallbackEvaluator.resolve(chain: plan.chain, policy: plan.policy)
      .evaluations
    var opened = false
    for (candidate, evaluation) in zip(plan.chain, evaluations) {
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

  private func gateRecoveryWait(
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
    let opened = Self.detectOpenedCandidate(in: &wait, plan: plan, changes: changes)
    let detail = Self.exhaustedDetail(
      chain: plan.chain, policy: plan.policy, ledger: FallbackCycleLedger(), reason: wait.reason,
      previous: wait.detail)
    session.recoveryWait = wait
    if opened || !detail.hasRecoverableQuotaCandidate {
      requestRecoveryProbe(session, changes: changes)
      return
    }
    wait.detail = detail
    wait.excludedUntilTimer.formIntersection(plan.chain.map(\.key))
    var nextBaselineUsable = Self.recoveryBaseline(chain: plan.chain, policy: plan.policy).usable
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

@MainActor
private final class HarnessResumeOnce<Value> {
  private var continuation: CheckedContinuation<Value, Never>?

  init(_ continuation: CheckedContinuation<Value, Never>) {
    self.continuation = continuation
  }

  func resume(returning value: Value) {
    guard let continuation else { return }
    self.continuation = nil
    continuation.resume(returning: value)
  }
}
