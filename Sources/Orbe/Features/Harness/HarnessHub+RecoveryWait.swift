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
      var recovered: [HarnessDelivery] = []
      withDatabaseBatch {
        session.appendCommitted(.fallbackExhausted(.init(mode: .stopped, detail: detail)))
        recovered = session.takeHumanInputsDemotingOthers()
        setUnreadCompletion(true)
      }
      showRootExhaustedStopBanner(detail)
      if !recovered.isEmpty { notify(.recoveredInput(recovered)) }
      notify(.sessionsChanged)
      return
    }
    failChildWithoutTurn(session, reason: childFailureReason, fallbackExhausted: detail)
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
      detail: detail, nextProbeAt: nextProbeAt, baselineChain: plan.chain,
      baselineUsable: baseline.usable, excludedUntilTimer: baseline.launchable)
    session.appendCommitted(.fallbackExhausted(.init(mode: .waitingRecovery, detail: detail)))
    scheduleRecoveryTimer(session)
    setUnreadCompletion(false)
    notify(.sessionsChanged)
  }

  static func recoveryBaseline(
    chain: [HarnessFallbackCandidate], policy: HarnessFallbackPolicyContext
  ) -> (usable: [HarnessFallbackCandidate: Bool], launchable: Set<HarnessFallbackCandidate>) {
    let evaluations = HarnessFallbackEvaluator.resolve(chain: chain, policy: policy).evaluations
    var usable: [HarnessFallbackCandidate: Bool] = [:]
    var launchable = Set<HarnessFallbackCandidate>()
    for (candidate, evaluation) in zip(chain, evaluations) {
      usable[candidate] = evaluation.isLaunchable
      if evaluation.isLaunchable { launchable.insert(candidate) }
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
      session.appendCommitted(.cancelled(cause: .interrupt, waits: []))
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
    if wait.isProbing { root.cancelInFlightHandoff() }
    if wait.inProgressTurn != nil {
      root.appendCommitted(.cancelled(cause: .interrupt, waits: []))
    }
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
