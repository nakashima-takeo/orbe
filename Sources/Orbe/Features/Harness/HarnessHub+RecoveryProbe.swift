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
    defer { finishRecoveryProbe(session, generation: generation) }

    var claudeVerified = recoveryServices.hasLiveQuotaConnection(.claude)
    session.fallbackCycle = FallbackCycleLedger()
    switch trigger {
    case .timer:
      session.recoveryWait?.excludedFromUsageProbeUntilTimer.removeAll()
      let kinds = Array(Set(wait.detail.candidates.map(\.kind))).sorted {
        $0.rawValue < $1.rawValue
      }
      guard let verified = await refreshUsageCancellably(session, kinds: kinds),
        isRecoveryWaitCurrent(session, generation: generation)
      else { return }
      session.recoveryWait?.activeProbeCanceller = nil
      session.recoveryWait?.excludedUntilTimer = []
      claudeVerified = verified.contains(.claude)
    case .policyChange:
      for candidate in wait.excludedUntilTimer {
        session.fallbackCycle.markTried(kind: candidate.kind, model: candidate.model)
      }
    }

    let cycle = HarnessAutoFallbackCycle(
      reason: wait.reason, budget: wait.inProgressTurn, allowCurrent: false,
      recovery: .init(
        generation: generation, previous: wait.detail, claudeVerified: claudeVerified))
    let run = await runAutoFallbackCycle(
      session, cycle, isValid: { isRecoveryWaitCurrent(session, generation: generation) })
    guard isRecoveryWaitCurrent(session, generation: generation) else { return }
    switch run {
    case .aborted:
      return
    case .switched(let continuation):
      resumeFromRecoveryWait(session, continuation: continuation)
    case .stayCurrent, .unavailable:
      resumeFromRecoveryWait(session, continuation: .recovered)
    case .exhausted(let detail):
      if detail.hasRecoverableQuotaCandidate {
        rescheduleRecoveryWait(session, detail: detail, trigger: trigger)
      } else {
        stopRecoveryWaitExhausted(session, detail: detail)
      }
    }
  }

  private func refreshUsageCancellably(
    _ session: HarnessSession, kinds: [HarnessAgentKind]
  ) async -> Set<HarnessAgentKind>? {
    let refresh = recoveryServices.refreshUsage
    return await withCheckedContinuation { continuation in
      let once = HarnessResumeOnce(continuation)
      session.recoveryWait?.activeProbeCanceller = { once.resume(returning: nil) }
      Task { @MainActor in once.resume(returning: await refresh(kinds)) }
    }
  }

  private func isRecoveryWaitCurrent(_ session: HarnessSession, generation: UInt64) -> Bool {
    !closing && !session.stopped && session.recoveryWait?.generation == generation
  }

  private func finishRecoveryProbe(_ session: HarnessSession, generation: UInt64) {
    guard var wait = session.recoveryWait, wait.generation == generation else { return }
    wait.isProbing = false
    wait.activeProbeCanceller = nil
    wait.activeVerifyCanceller?()
    wait.activeVerifyCanceller = nil
    wait.activeVerifyKind = nil
    let deferred = wait.deferredPolicyChange
    wait.deferredPolicyChange = nil
    session.recoveryWait = wait
    if let deferred {
      gateRecoveryWait(session, reason: deferred)
    }
  }

  private func resumeFromRecoveryWait(
    _ session: HarnessSession, continuation: HarnessMessages.AutoFallbackContinuation
  ) {
    guard let wait = releaseRecoveryWait(session) else { return }
    if let budget = wait.inProgressTurn {
      session.pendingTurnContinuation = (budget, continuation)
    }
    notify(.sessionsChanged)
  }

  private func rescheduleRecoveryWait(
    _ session: HarnessSession, detail: HarnessFallbackExhaustedDetail, trigger: RecoveryProbeTrigger
  ) {
    guard var wait = session.recoveryWait, let plan = fallbackPlan(for: session) else {
      return
    }
    let baseline = Self.recoveryBaseline(chain: plan.chain, policy: plan.policy)
    if trigger == .timer { wait.backoffStep += 1 }
    if case .policyChange(.usage) = trigger {
      wait.excludedFromUsageProbeUntilTimer.formUnion(
        plan.chain.filter(session.fallbackCycle.isRuntimeExceeded))
    }
    wait.detail = detail
    wait.baselineChain = plan.chain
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
    guard let wait = session.recoveryWait else { return }
    guard wait.inProgressTurn != nil else {
      releaseRecoveryWait(session, preserveVerifiedChoices: true)
      stopUndeliveredExhausted(session, detail: detail)
      pruneVerifiedModelChoicesIfInactive()
      return
    }
    releaseRecoveryWait(session)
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
    reason: HarnessFallbackPolicyChangeReason
  ) -> Bool {
    let evaluations = HarnessFallbackEvaluator.resolve(chain: plan.chain, policy: plan.policy)
      .evaluations
    switch reason {
    case .usage(let kind, isManual: true):
      wait.excludedFromUsageProbeUntilTimer = wait.excludedFromUsageProbeUntilTimer.filter {
        $0.kind != kind
      }
    case .adapterConfiguration(let changedKinds):
      wait.excludedFromUsageProbeUntilTimer = wait.excludedFromUsageProbeUntilTimer.filter {
        !changedKinds.contains($0.kind)
      }
    default:
      break
    }
    var opened = false
    for (candidate, evaluation) in zip(plan.chain, evaluations) {
      guard evaluation.isLaunchable else {
        wait.baselineUsable[candidate] = false
        wait.excludedUntilTimer.remove(candidate)
        continue
      }
      if case .usage(_, isManual: false) = reason,
        wait.excludedFromUsageProbeUntilTimer.contains(candidate)
      {
        continue
      }
      if case .adapterConfiguration(let changedKinds) = reason,
        changedKinds.contains(candidate.kind)
      {
        wait.excludedUntilTimer.remove(candidate)
        opened = true
      } else if !wait.baselineChain.contains(candidate) {
        opened = true
      } else if wait.baselineUsable[candidate] == false,
        !wait.excludedUntilTimer.contains(candidate)
      {
        opened = true
      }
    }
    return opened
  }

  static func mergeDeferredPolicyChange(
    _ existing: HarnessFallbackPolicyChangeReason?,
    incoming: HarnessFallbackPolicyChangeReason
  ) -> HarnessFallbackPolicyChangeReason {
    switch (existing, incoming) {
    case (.adapterConfiguration(let existingKinds), .adapterConfiguration(let newKinds)):
      .adapterConfiguration(existingKinds.union(newKinds))
    case (.adapterConfiguration(let existingKinds), _):
      .adapterConfiguration(existingKinds)
    case (_, .adapterConfiguration(let newKinds)):
      .adapterConfiguration(newKinds)
    case (.usage(let kind, isManual: true), .usage(_, isManual: false)):
      .usage(kind, isManual: true)
    case (_, let incoming):
      incoming
    }
  }

  func gateRecoveryWait(_ session: HarnessSession, reason: HarnessFallbackPolicyChangeReason) {
    guard var wait = session.recoveryWait, !wait.isPausedForManualSwitch,
      wait.pendingProbe == nil
    else { return }
    if wait.isProbing {
      if case .usage(_, isManual: false) = reason { return }
      wait.deferredPolicyChange = Self.mergeDeferredPolicyChange(
        wait.deferredPolicyChange, incoming: reason)
      session.recoveryWait = wait
      return
    }
    guard let plan = fallbackPlan(for: session) else {
      requestRecoveryProbe(session, reason: reason)
      return
    }
    let opened = Self.detectOpenedCandidate(in: &wait, plan: plan, reason: reason)
    let detail = Self.exhaustedDetail(
      chain: plan.chain, policy: plan.policy, ledger: FallbackCycleLedger(), reason: wait.reason,
      previous: wait.detail)
    session.recoveryWait = wait
    if opened || !detail.hasRecoverableQuotaCandidate {
      requestRecoveryProbe(session, reason: reason)
      return
    }
    wait.detail = detail
    wait.baselineChain = plan.chain
    var nextBaselineUsable = Self.recoveryBaseline(chain: plan.chain, policy: plan.policy).usable
    for candidate in wait.excludedFromUsageProbeUntilTimer
    where wait.baselineUsable[candidate] == false {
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
    _ session: HarnessSession, reason: HarnessFallbackPolicyChangeReason
  ) {
    guard var wait = session.recoveryWait else { return }
    wait.cancelTimer?()
    wait.cancelTimer = nil
    wait.pendingProbe = .policyChange(reason)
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
