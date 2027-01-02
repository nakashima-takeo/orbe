import Foundation

extension HarnessHub {
  func settleExhaustion(
    _ session: HarnessSession,
    detail: HarnessFallbackExhaustedDetail,
    reason: HarnessAutoFallbackReason,
    budget: ActiveTurnBudget?
  ) -> HarnessFallbackExhaustedDetail? {
    let plan = fallbackPlan(for: session, phase: .enteringRecovery)
    let settled =
      plan.map {
        exhaustedDetail(
          of: session, plan: $0, ledger: session.fallbackCycle, reason: reason, previous: detail)
      } ?? detail
    let usedVerifiedAgyQuota = session.fallbackCycle.verifiedAgyQuota != nil
    session.fallbackCycle = FallbackCycleLedger()
    guard settled.hasRecoverableQuotaCandidate, let plan,
      !hasInputReservedForNextTurnModel(session)
    else { return settled }
    enterRecoveryWait(session, detail: settled, reason: reason, budget: budget, plan: plan)
    if usedVerifiedAgyQuota { gateRecoveryWait(session, reason: .usage(.agy)) }
    return nil
  }

  func stopUndeliveredExhausted(
    _ session: HarnessSession,
    detail: HarnessFallbackExhaustedDetail,
    childFailureReason: String = HarnessMessages.fallbackExhaustedStopReason,
    phase: HarnessFallbackPhase = .launch
  ) {
    guard !session.isRoot else {
      let entry = HarnessEntry.fallbackExhausted(.init(mode: .stopped, detail: detail))
      stopRoot(recording: entry) { _ in
        recordStoppedRetry(phase: phase)
        rootExhaustedStopBanner = detail
      }
      return
    }
    failChildWithoutTurn(session, reason: childFailureReason, fallbackExhausted: detail)
  }

  func stopRoot(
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
    let unconfirmed = activeUnidentifiedLimitReasons(in: budget, for: session)
    let baseline = Self.recoveryBaseline(plan, unconfirmedLimits: unconfirmed)
    let nextProbeAt = recoveryServices.timing.nextProbeDate(
      recoveryDates: Self.recoveryDates(detail), backoffStep: 0, isInitial: true, now: now())
    session.recoveryWait = HarnessSessionRecoveryWait(
      generation: lastRecoveryWaitGeneration, agyResumeTarget: session.agyResumeTarget,
      inProgressTurn: budget, reason: reason,
      detail: detail, nextProbeAt: nextProbeAt,
      needsWaitingEntry: session.needsWaitingEntry,
      baselineUsable: baseline.usable, excludedUntilTimer: baseline.launchable)
    commitWaitingRecoveryEntryIfNeeded(session)
    scheduleRecoveryTimer(session)
    setUnreadCompletion(false)
    notify(.sessionsChanged)
  }

  func unavailableContinuationReason(
    _ session: HarnessSession, budget: ActiveTurnBudget
  ) -> HarnessAutoFallbackReason? {
    if let plan = fallbackPlan(for: session) {
      let current = evaluateCurrent(session, policy: plan.policy)
      guard plan.defersAgyConnection || !current.isLaunchable else { return nil }
      return HarnessAutoFallbackReason(plan.unavailability(of: current))
    }
    guard requiresManualRetryForCurrent(session, budget: budget) else { return nil }
    return HarnessAutoFallbackReason(.manualRetryRequired)
  }

  func holdContinuationIfUnavailable(_ session: HarnessSession) -> Bool {
    guard let pending = session.pendingTurnContinuation else { return false }
    guard let plan = fallbackPlan(for: session) else {
      guard requiresManualRetryForCurrent(session, budget: pending.budget) else { return false }
      session.pendingTurnContinuation = nil
      session.activityStartedAt = nil
      onSessionTurnEnded(
        session,
        result: .failed(
          HarnessTurnFailure(
            message: HarnessMessages.fallbackExhaustedStopReason,
            kind: .fallbackExhausted(
              Self.exhaustedDetail(of: session, reason: .manualRetryRequired),
              phase: .launch))))
      notify(.sessionsChanged)
      return true
    }
    let current = evaluateCurrent(session, policy: plan.policy)
    guard plan.defersAgyConnection || !current.isLaunchable else { return false }
    let unavailability = plan.unavailability(of: current)
    lastRecoveryWaitGeneration &+= 1
    var wait = HarnessSessionRecoveryWait(
      generation: lastRecoveryWaitGeneration, agyResumeTarget: session.agyResumeTarget,
      inProgressTurn: pending.budget,
      reason: HarnessAutoFallbackReason(unavailability),
      detail: Self.exhaustedDetail(of: session, reason: unavailability),
      nextProbeAt: now(), baselineUsable: [:], excludedUntilTimer: [])
    wait.needsWaitingEntry = pending.continuation.isSwitched
    wait.pendingProbe = .policyChange(RecoveryPolicyChangeSet(.usage(session.kind)))
    session.pendingTurnContinuation = nil
    session.recoveryWait = wait
    notify(.sessionsChanged)
    return true
  }

  static func recoveryBaseline(
    _ plan: HarnessSessionFallbackPlan,
    unconfirmedLimits: ActiveTurnBudget.ActiveUnidentifiedLimits = .init()
  ) -> (usable: [HarnessFallbackCandidateKey: Bool], launchable: Set<HarnessFallbackCandidateKey>) {
    let chain = plan.selectableChain
    let evaluations = HarnessFallbackEvaluator.resolve(chain: chain, policy: plan.policy)
      .evaluations
    var usable: [HarnessFallbackCandidateKey: Bool] = [:]
    var launchable = Set<HarnessFallbackCandidateKey>()
    for (candidate, evaluation) in zip(chain, evaluations) {
      let isLaunchable =
        evaluation.isLaunchable && unconfirmedLimits.reason(for: candidate.key) == nil
      usable[candidate.key] = isLaunchable
      if isLaunchable { launchable.insert(candidate.key) }
    }
    return (usable, launchable)
  }

  static func recoveryDates(_ detail: HarnessFallbackExhaustedDetail) -> [Date?] {
    detail.candidates.filter(\.reason.isRecoverableQuota).map {
      $0.reason.resetAtMs.map(Date.init(millisSince1970:))
    }
  }

  func commitWaitingRecoveryEntryIfNeeded(_ session: HarnessSession) {
    guard var wait = session.recoveryWait, wait.needsWaitingEntry else { return }
    wait.needsWaitingEntry = false
    session.recoveryWait = wait
    session.appendCommitted(
      .fallbackExhausted(.init(mode: .waitingRecovery, detail: wait.detail)))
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
    if wait.pendingProbe == nil {
      commitWaitingRecoveryEntryIfNeeded(root)
      scheduleRecoveryTimer(root)
    }
    notify(.sessionsChanged)
    root.reconcile()
  }

  func settleRecoveryWaitAfterManualSwitch(_ session: HarnessSession) {
    guard session.recoveryWait?.isPausedForManualSwitch == true,
      let wait = releaseRecoveryWait(session)
    else { return }
    if wait.inProgressTurn != nil {
      abandonSuspendedTurn(of: session)
    }
    let recovered = session.takeHumanInputsDemotingOthers()
    if !recovered.isEmpty { notify(.recoveredInput(recovered)) }
  }

  func releaseRootRecoveryWait() {
    let root = rootSession
    rootExhaustedStopBanner = nil
    pruneVerifiedModelChoicesIfInactive()
    guard let wait = releaseRecoveryWait(root) else { return }
    if wait.isProbing { root.cancelConnectionReplacement() }
    if wait.inProgressTurn != nil {
      abandonSuspendedTurn(of: root)
    } else {
      root.markInputWaitingEntryRecorded()
    }
  }

  private func abandonSuspendedTurn(of session: HarnessSession) {
    let inputs = session.transcript.committed.interruptedInputs
    session.appendCommitted(.cancelled(cause: .interrupt, waits: []))
    guard !inputs.steered.isEmpty else { return }
    session.enqueue(
      delivery: HarnessMessages.notice(cause: .interrupt, inputs: inputs), answers: nil,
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
