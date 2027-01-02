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

    var cycle = HarnessAutoFallbackCycle(
      reason: wait.reason, budget: wait.inProgressTurn, allowedCurrent: nil,
      initialModelRevision: session.currentModelRevision,
      recovery: .init(generation: generation, previous: wait.detail))
    let run = await runAutoFallbackCycle(
      session, &cycle, isValid: { isRecoveryWaitCurrent(session, generation: generation) })
    guard isRecoveryWaitCurrent(session, generation: generation) else { return }
    interrupted = finishRecoveryProbeRun(run, for: session, trigger: trigger)
  }

  private func finishRecoveryProbeRun(
    _ run: HarnessAutoFallbackRun, for session: HarnessSession, trigger: RecoveryProbeTrigger
  ) -> Bool {
    switch run {
    case .aborted:
      return true
    case .switched:
      resumeFromRecoveryWait(session, continuation: .switched)
      return false
    case .unavailable:
      if requiresManualRetryForCurrent(session) {
        stopRecoveryWaitExhausted(
          session, detail: Self.exhaustedDetail(of: session, reason: .manualRetryRequired))
        return false
      }
      let unavailable =
        session.kind == .agy
        && fallbackLaunchContext().map {
          sessionPlan(for: session, launch: $0).policy.quotasByKind[.agy]?.state == .unavailable
        } == true
      resumeFromRecoveryWait(session, continuation: unavailable ? .unconfirmed : .recovered)
      return false
    case .stayCurrent:
      let unavailable =
        session.kind == .agy
        && fallbackPlan(for: session)?.policy.quotasByKind[.agy]?.state == .unavailable
      resumeFromRecoveryWait(session, continuation: unavailable ? .unconfirmed : .recovered)
      return false
    case .exhausted(let detail):
      if detail.hasRecoverableQuotaCandidate {
        rescheduleRecoveryWait(session, detail: detail, trigger: trigger)
      } else if session.recoveryWait?.deferredPolicyChange != nil {
        return true
      } else {
        stopRecoveryWaitExhausted(session, detail: detail)
      }
      return false
    }
  }

  private func currentAgyAdapterCommand(for session: HarnessSession) -> HarnessAdapterCommand? {
    session.connection?.kind == .agy
      ? session.connection?.adapterCommand
      : recoveryServices.agyAdapterCommand?()?.inDirectory(cwd)
  }

  func activeUnidentifiedLimitReasons(
    in budget: ActiveTurnBudget?, for session: HarnessSession
  ) -> [HarnessFallbackCandidateKey: HarnessFallbackExhaustedCandidateReason] {
    guard let budget, !budget.unidentifiedLimits.isEmpty else { return [:] }
    let current = currentAgyAdapterCommand(for: session)
    var reasons: [HarnessFallbackCandidateKey: HarnessFallbackExhaustedCandidateReason] = [:]
    for (target, limit) in budget.unidentifiedLimits where current.hasSameTarget(as: target.adapter)
    {
      let confirmed = recoveryServices.agyQueryProgress(target.adapter, target.model).recovered
      if let reason = limit.exclusion(at: now(), confirmed: confirmed) {
        reasons[HarnessFallbackCandidateKey(kind: .agy, model: target.model)] = reason
      }
    }
    return reasons
  }

  func excludeUnconfirmedLimits(
    _ budget: inout ActiveTurnBudget, for session: HarnessSession,
    policy: HarnessFallbackPolicyContext? = nil
  ) {
    guard !budget.unidentifiedLimits.isEmpty else { return }
    let current = currentAgyAdapterCommand(for: session)
    for (target, limit) in budget.unidentifiedLimits where current.hasSameTarget(as: target.adapter)
    {
      let key = HarnessFallbackCandidateKey(kind: .agy, model: target.model)
      let confirmed = recoveryServices.agyQueryProgress(target.adapter, target.model).recovered
      if let reason = limit.exclusion(at: now(), confirmed: confirmed) {
        session.fallbackCycle.triedCandidates.insert(key)
        let isLaunchable =
          policy.map {
            HarnessFallbackEvaluator.evaluate(kind: .agy, model: target.model, policy: $0)
              .isLaunchable
          } ?? true
        if isLaunchable {
          session.fallbackCycle.failureReasons[key] = reason
        }
      } else {
        budget.unidentifiedLimits[target] = nil
      }
    }
  }

  func requiresManualRetryForCurrent(
    _ session: HarnessSession, budget: ActiveTurnBudget? = nil
  ) -> Bool {
    guard session.kind == .agy else { return false }
    if let launch = fallbackLaunchContext() {
      let current = evaluateCurrent(
        session, policy: sessionPlan(for: session, launch: launch).policy)
      if current.requiresManualRetry {
        return true
      }
    }
    guard let model = session.currentModel else { return false }
    let key = HarnessFallbackCandidateKey(kind: .agy, model: model)
    return activeUnidentifiedLimitReasons(
      in: budget ?? session.recoveryWait?.inProgressTurn, for: session)[key]
      == .manualRetryRequired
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
      guard session.process == .ready else {
        if session.waits.isEmpty {
          session.activityStartedAt = (!session.stopped && session.hasStartingInbox) ? now() : nil
        }
        onSessionTurnEnded(
          session, result: .failed(.general(HarnessMessages.turnConnectionLostError)))
        notify(.sessionsChanged)
        return
      }
      session.pendingTurnContinuation = (budget, continuation)
    } else {
      session.markInputRecovered(switched: continuation == .switched)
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
    let unconfirmed = activeUnidentifiedLimitReasons(in: wait.inProgressTurn, for: session)
    var baseline = Self.recoveryBaseline(plan, unconfirmedLimits: unconfirmed)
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
    commitWaitingRecoveryEntryIfNeeded(session)
    scheduleRecoveryTimer(session)
    notify(.sessionsChanged)
  }

  private func stopRecoveryWaitExhausted(
    _ session: HarnessSession, detail: HarnessFallbackExhaustedDetail
  ) {
    guard let wait = releaseRecoveryWait(session, preserveVerifiedChoices: true) else { return }
    defer { pruneVerifiedModelChoicesIfInactive() }
    guard wait.inProgressTurn != nil else {
      stopUndeliveredExhausted(session, detail: detail, phase: .enteringRecovery)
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
