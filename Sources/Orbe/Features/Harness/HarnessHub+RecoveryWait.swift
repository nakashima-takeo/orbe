import Foundation

extension HarnessHub {
  func settleUndeliveredExhaustion(
    _ session: HarnessSession,
    detail: HarnessFallbackExhaustedDetail,
    reason: HarnessAutoFallbackReason
  ) {
    session.fallbackCycle = FallbackCycleLedger()
    if detail.hasRecoverableQuotaCandidate, let plan = fallbackPlan(for: session) {
      enterRecoveryWait(session, detail: detail, reason: reason, budget: nil, plan: plan)
      return
    }
    stopUndeliveredExhausted(session, detail: detail)
  }

  func stopUndeliveredExhausted(
    _ session: HarnessSession,
    detail: HarnessFallbackExhaustedDetail,
    childFailureReason: String = HarnessMessages.fallbackExhaustedStopReason
  ) {
    guard !session.isRoot else {
      let entry = HarnessEntry.fallbackExhausted(.init(mode: .stopped, detail: detail))
      stopRootBeforeTurn(recording: entry) { _ in rootExhaustedStopBanner = detail }
      return
    }
    failChildWithoutTurn(session, reason: childFailureReason, fallbackExhausted: detail)
  }

  func stopRootBeforeTurn(
    recording entry: HarnessEntry, settling settle: (_ returnsInput: Bool) -> Void
  ) {
    var recovered: [HarnessDelivery] = []
    withDatabaseBatch {
      rootSession.appendCommitted(entry)
      recovered = rootSession.takeHumanInputsDemotingOthers()
      settle(!recovered.isEmpty)
      setUnreadCompletion(true)
    }
    if !recovered.isEmpty { notify(.recoveredInput(recovered)) }
    notify(.sessionsChanged)
  }

  func enterRecoveryWait(
    _ session: HarnessSession,
    detail: HarnessFallbackExhaustedDetail,
    reason: HarnessAutoFallbackReason,
    budget: ActiveTurnBudget?,
    plan: HarnessSessionFallbackPlan
  ) {
    lastRecoveryWaitGeneration &+= 1
    let baseline = Self.recoveryBaseline(chain: plan.chain, policy: plan.policy)
    let nextProbeAt = recoveryServices.timing.nextProbeDate(
      recoveryDates: Self.recoveryDates(detail), backoffStep: 0, isInitial: true, now: now())
    session.fallbackCycle = FallbackCycleLedger()
    session.recoveryWait = HarnessSessionRecoveryWait(
      generation: lastRecoveryWaitGeneration, inProgressTurn: budget, reason: reason,
      detail: detail, nextProbeAt: nextProbeAt,
      baselineUsable: baseline.usable, excludedUntilTimer: baseline.launchable)
    session.appendCommitted(.fallbackExhausted(.init(mode: .waitingRecovery, detail: detail)))
    scheduleRecoveryTimer(session)
    setUnreadCompletion(false)
    notify(.sessionsChanged)
  }

  static func recoveryBaseline(
    chain: [HarnessFallbackCandidate], policy: HarnessFallbackPolicyContext
  ) -> (usable: [HarnessFallbackCandidateKey: Bool], launchable: Set<HarnessFallbackCandidateKey>) {
    let evaluations = HarnessFallbackEvaluator.resolve(chain: chain, policy: policy).evaluations
    var usable: [HarnessFallbackCandidateKey: Bool] = [:]
    var launchable = Set<HarnessFallbackCandidateKey>()
    for (candidate, evaluation) in zip(chain, evaluations) {
      usable[candidate.key] = evaluation.isLaunchable
      if evaluation.isLaunchable { launchable.insert(candidate.key) }
    }
    return (usable, launchable)
  }

  static func recoveryDates(_ detail: HarnessFallbackExhaustedDetail) -> [Date?] {
    detail.candidates.filter(\.reason.isRecoverableQuota).map {
      $0.reason.resetAtMs.map(Date.init(millisSince1970:))
    }
  }

  func scheduleRecoveryTimer(_ session: HarnessSession) {
    guard var wait = session.recoveryWait else { return }
    wait.cancelTimer?()
    let generation = wait.generation
    let fireAt = wait.nextProbeAt
    wait.cancelTimer = recoveryServices.scheduleTimer(fireAt) { [weak self, weak session] in
      guard let self, let session, !self.closing, var current = session.recoveryWait,
        current.generation == generation, !current.isPausedForManualSwitch
      else { return }
      current.cancelTimer = nil
      current.pendingProbe = .timer
      session.recoveryWait = current
      session.reconcile()
    }
    session.recoveryWait = wait
  }

  @discardableResult
  func releaseRecoveryWait(
    _ session: HarnessSession, preserveVerifiedChoices: Bool = false
  ) -> HarnessSessionRecoveryWait? {
    guard let wait = session.recoveryWait else { return nil }
    wait.cancelTimer?()
    wait.activeProbeCanceller?()
    wait.activeVerifyCanceller?()
    session.recoveryWait = nil
    session.pendingTurnContinuation = nil
    session.fallbackCycle = FallbackCycleLedger()
    if !preserveVerifiedChoices { pruneVerifiedModelChoicesIfInactive() }
    return wait
  }

  func pauseRecoveryWaitForManualSwitch(_ root: HarnessSession) {
    guard var wait = root.recoveryWait else { return }
    wait.cancelTimer?()
    wait.cancelTimer = nil
    wait.pendingProbe = nil
    wait.isPausedForManualSwitch = true
    root.recoveryWait = wait
  }

  func resumePausedRecoveryWait(_ root: HarnessSession) {
    guard var wait = root.recoveryWait, wait.isPausedForManualSwitch else { return }
    wait.isPausedForManualSwitch = false
    if wait.nextProbeAt <= now() { wait.pendingProbe = .timer }
    root.recoveryWait = wait
    if wait.pendingProbe == nil { scheduleRecoveryTimer(root) }
    notify(.sessionsChanged)
    root.reconcile()
  }

  func settleRecoveryWaitAfterManualSwitch(_ session: HarnessSession) {
    guard session.recoveryWait?.isPausedForManualSwitch == true,
      let wait = releaseRecoveryWait(session)
    else { return }
    if wait.inProgressTurn != nil {
      abandonSuspendedTurn(of: session)
      return
    }
    let recovered = session.takeHumanInputsDemotingOthers()
    if !recovered.isEmpty { notify(.recoveredInput(recovered)) }
  }

  func releaseRootRecoveryWaitForNewInput() {
    let root = rootSession
    rootExhaustedStopBanner = nil
    pruneVerifiedModelChoicesIfInactive()
    guard let wait = releaseRecoveryWait(root) else { return }
    if wait.isProbing { root.cancelConnectionReplacement() }
    if wait.inProgressTurn != nil { abandonSuspendedTurn(of: root) }
  }

  private func abandonSuspendedTurn(of session: HarnessSession) {
    let steered = session.transcript.committed.inputsSteeredIntoInterruptedTurn
    session.appendCommitted(.cancelled(cause: .interrupt, waits: []))
    guard !steered.isEmpty else { return }
    session.enqueue(
      delivery: HarnessMessages.notice(cause: .interrupt, steeredInputs: steered), answers: nil,
      startsTurn: false)
  }

  func showRootExhaustedStopBanner(_ detail: HarnessFallbackExhaustedDetail) {
    rootExhaustedStopBanner = detail
    notify(.sessionsChanged)
  }

  func dismissRootExhaustedStopBanner() {
    guard rootExhaustedStopBanner != nil else { return }
    rootExhaustedStopBanner = nil
    pruneVerifiedModelChoicesIfInactive()
    notify(.sessionsChanged)
  }
}
