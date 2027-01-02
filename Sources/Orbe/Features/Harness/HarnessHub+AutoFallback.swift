import Foundation

enum HarnessFallbackSelection: Equatable {
  case stayCurrent
  case candidate(HarnessFallbackCandidate, rank: Int)
  case exhausted
}

enum HarnessAutoFallbackRun: Equatable {
  case switched(HarnessMessages.TurnContinuation)
  case stayCurrent
  case exhausted(HarnessFallbackExhaustedDetail)
  case unavailable
  case aborted
}

struct HarnessAutoFallbackCycle {
  let reason: HarnessAutoFallbackReason
  var budget: ActiveTurnBudget?
  let allowedCurrent: AllowedCurrent?
  let initialModelRevision: UInt64
  var recovery: Recovery?

  struct AllowedCurrent: Equatable {
    let kind: HarnessAgentKind
    let model: String?
  }

  struct Recovery {
    let generation: UInt64
    let previous: HarnessFallbackExhaustedDetail?
  }
}

extension HarnessHub {
  func selectFallbackCandidate(
    _ session: HarnessSession, plan: HarnessSessionFallbackPlan, cycle: HarnessAutoFallbackCycle
  ) -> HarnessFallbackSelection {
    let untried = plan.untried(in: session.fallbackCycle)
    let resolution = HarnessFallbackEvaluator.resolve(
      chain: untried, policy: plan.policy, verifiedModels: session.fallbackCycle.verifiedModels)
    func pick(_ index: Int) -> HarnessFallbackSelection {
      let candidate = untried[index]
      if session.currentModelRevision == cycle.initialModelRevision,
        session.process == .ready, candidate.kind == session.kind,
        candidate.model == session.currentModel
      {
        return .stayCurrent
      }
      let rank = (plan.chain.firstIndex { $0.key == candidate.key } ?? index) + 1
      return .candidate(candidate, rank: rank)
    }
    if let index = resolution.selectedIndex, resolution.evaluations[index].isUsable {
      return pick(index)
    }
    if !plan.defersAgyConnection, session.currentModelRevision == cycle.initialModelRevision,
      let allowed = cycle.allowedCurrent, session.kind == allowed.kind,
      session.currentModel == allowed.model,
      evaluateCurrent(session, policy: plan.policy).isLaunchable
    {
      return .stayCurrent
    }
    if let index = resolution.selectedIndex { return pick(index) }
    return .exhausted
  }

  private func matchedManualRetry(
    for session: HarnessSession, plan: HarnessSessionFallbackPlan,
    current: HarnessCandidateEvaluation
  ) -> HarnessAgyManualRetry? {
    let batch = session.inboxSplitForNextTurn().batch
    guard session.isRoot, !session.isResumingFromRecovery, !plan.defersAgyConnection,
      session.fallbackCycle.triedCandidates.isEmpty,
      let limit = current.retryLimit,
      batch.contains(where: { $0.retryLimit.map { limit.isCovered(by: $0) } == true }),
      let adapter = session.connection?.adapterCommand
    else { return nil }
    return .init(adapter: adapter, model: session.currentModel, limit: limit)
  }

  func autoFallbackBeforeTurn(_ session: HarnessSession) async -> HarnessPreTurnFallbackOutcome {
    guard !closing, !session.stopped, let launch = fallbackLaunchContext() else {
      return .proceed()
    }
    let plan = sessionPlan(for: session, launch: launch)
    let current = evaluateCurrent(session, policy: plan.policy)
    if let retry = matchedManualRetry(for: session, plan: plan, current: current) {
      return .proceed(agyManualRetry: retry)
    }
    if !plan.defersAgyConnection,
      current.isUsable || (current.isLaunchable && session.hasRecoveredInputForConnection)
    {
      return .proceed()
    }
    if session.autoFallbackDisabled {
      guard !plan.defersAgyConnection && current.isLaunchable else {
        stopUndeliveredExhausted(
          session,
          detail: Self.exhaustedDetail(of: session, reason: plan.unavailability(of: current)),
          childFailureReason: HarnessMessages.fallbackDisabledUnavailableReason)
        return .handled
      }
      return .proceed()
    }
    if plan.chain.isEmpty, !plan.defersAgyConnection, current.requiresManualRetry {
      stopUndeliveredExhausted(
        session, detail: Self.exhaustedDetail(of: session, reason: .manualRetryRequired))
      return .handled
    }
    guard !plan.chain.isEmpty || plan.defersAgyConnection else { return .proceed() }
    let reason = HarnessAutoFallbackReason(plan.unavailability(of: current))
    let allowedCurrent =
      current.isLaunchable
      ? HarnessAutoFallbackCycle.AllowedCurrent(kind: session.kind, model: session.currentModel)
      : nil
    var cycle = HarnessAutoFallbackCycle(
      reason: reason, budget: nil, allowedCurrent: allowedCurrent,
      initialModelRevision: session.currentModelRevision)
    let run = await runAutoFallbackCycle(session, &cycle, isValid: { session.hasStartingInbox })
    switch run {
    case .switched:
      return .handled
    case .stayCurrent, .unavailable:
      return .proceed()
    case .aborted:
      session.fallbackCycle = FallbackCycleLedger()
      return .handled
    case .exhausted(let detail):
      if let stopped = settleExhaustion(session, detail: detail, reason: reason, budget: nil) {
        stopUndeliveredExhausted(session, detail: stopped, phase: .enteringRecovery)
      }
      return .handled
    }
  }

  func handleTurnQuotaExceeded(
    _ session: HarnessSession,
    failure: HarnessTurnFailure,
    recordOutcome: HarnessUsageStore.RuntimeQuotaRecordOutcome?,
    budget: inout ActiveTurnBudget
  ) async -> HarnessTurnHandling {
    guard !closing, !session.stopped, case .quotaExceeded(let exceeded) = failure.kind else {
      return .notApplicable
    }
    switch exceeded.source {
    case .agyWarningVerified(let quota):
      session.fallbackCycle.verifiedAgyQuota = quota
      session.fallbackCycle.verifiedAgyModel = session.currentModel
    case .acpError:
      if session.kind == .agy, let verified = session.fallbackCycle.verifiedAgyQuota,
        let patched = verified.quota.applyingRuntimeExceeded(
          exceeded, model: session.currentModel, hints: .empty, at: now())
      {
        session.fallbackCycle.verifiedAgyQuota?.quota = patched
      }
    }
    guard let plan = fallbackPlan(for: session) else {
      if !session.autoFallbackDisabled, session.kind == .agy,
        let launch = fallbackLaunchContext()
      {
        let currentPlan = sessionPlan(for: session, launch: launch)
        let current = evaluateCurrent(session, policy: currentPlan.policy)
        let needsUnidentifiedLimit =
          recordOutcome.map { $0 != .recordedForModel } ?? current.exhaustedPools.isEmpty
        let unidentifiedManualRetry =
          exceeded.source == .acpError && needsUnidentifiedLimit
          && (exceeded.resetsAt.map { $0 <= now() } ?? true)
          && session.connection?.agyUsage == nil
        if current.requiresManualRetry || unidentifiedManualRetry {
          return .finish(
            .failed(
              HarnessTurnFailure(
                message: HarnessMessages.fallbackExhaustedStopReason,
                kind: .fallbackExhausted(
                  Self.exhaustedDetail(of: session, reason: .manualRetryRequired),
                  phase: .launch))))
        }
      }
      return .notApplicable
    }
    let current = evaluateCurrent(session, policy: plan.policy)
    let reason = HarnessAutoFallbackReason(
      plan.unavailability(of: current), exceededResetAt: exceeded.resetsAt)
    session.fallbackCycle.markRuntimeExceeded(kind: session.kind, model: session.currentModel)
    let needsUnidentifiedLimit =
      recordOutcome.map { $0 != .recordedForModel } ?? current.exhaustedPools.isEmpty
    if session.kind == .agy, exceeded.source == .acpError, needsUnidentifiedLimit,
      let adapter = session.connection?.adapterCommand
    {
      let key = ActiveTurnBudget.AgyTarget(adapter: adapter.target, model: session.currentModel)
      if let reset = exceeded.resetsAt, reset > now() {
        budget.unidentifiedLimits[key] = .until(reset)
      } else if session.connection?.agyUsage == nil {
        budget.unidentifiedLimits[key] = .manualRetry
      } else {
        budget.unidentifiedLimits[key] = .query(
          after: recoveryServices.agyQueryProgress(adapter, session.currentModel).started)
      }
    }
    return await continueDeliveredTurn(session, budget: &budget, reason: reason)
  }

  func continueDeliveredTurn(
    _ session: HarnessSession, budget: inout ActiveTurnBudget, reason: HarnessAutoFallbackReason
  ) async -> HarnessTurnHandling {
    let turnState = session.turn
    var cycle = HarnessAutoFallbackCycle(
      reason: reason, budget: budget, allowedCurrent: nil,
      initialModelRevision: session.currentModelRevision)
    let run = await runAutoFallbackCycle(
      session, &cycle,
      isValid: { turnState?.cancelled == nil && turnState?.forcedFailureReason == nil })
    if let updated = cycle.budget { budget = updated }
    switch run {
    case .switched(let continuation):
      return .continueTurn(continuation)
    case .stayCurrent, .unavailable, .aborted:
      return .notApplicable
    case .exhausted(let detail):
      guard let stopped = settleExhaustion(session, detail: detail, reason: reason, budget: budget)
      else {
        return .suspended
      }
      return .finish(
        .failed(
          HarnessTurnFailure(
            message: HarnessMessages.fallbackExhaustedStopReason,
            kind: .fallbackExhausted(stopped, phase: .enteringRecovery))))
    }
  }

  func runAutoFallbackCycle(
    _ session: HarnessSession,
    _ cycle: inout HarnessAutoFallbackCycle,
    isValid: () -> Bool
  ) async -> HarnessAutoFallbackRun {
    let reason = cycle.reason
    while true {
      guard !closing, !session.stopped, isValid() else { return .aborted }
      if isApprovalPolicySwitching {
        await waitForApprovalPolicySwitchToFinish()
        continue
      }
      guard let plan = fallbackPlan(for: session) else {
        if requiresManualRetryForCurrent(session, budget: cycle.budget) {
          return .exhausted(Self.exhaustedDetail(of: session, reason: .manualRetryRequired))
        }
        return .unavailable
      }
      excludeUnconfirmedLimitsForCycle(&cycle, session: session, plan: plan)
      switch selectFallbackCandidate(session, plan: plan, cycle: cycle) {
      case .stayCurrent:
        return .stayCurrent
      case .exhausted:
        return .exhausted(
          exhaustedDetail(
            of: session, plan: plan, ledger: session.fallbackCycle, reason: reason,
            previous: cycle.recovery?.previous))
      case .candidate(let candidate, let rank):
        if let outcome = await attemptFallbackCandidate(
          candidate, rank: rank, session: session, cycle: cycle)
        {
          return outcome
        }
      }
    }
  }

  private func excludeUnconfirmedLimitsForCycle(
    _ cycle: inout HarnessAutoFallbackCycle, session: HarnessSession,
    plan: HarnessSessionFallbackPlan
  ) {
    guard cycle.budget != nil else { return }
    excludeUnconfirmedLimits(&cycle.budget!, for: session, plan: plan)
    if let generation = cycle.recovery?.generation, session.recoveryWait?.generation == generation {
      session.recoveryWait?.inProgressTurn = cycle.budget
    }
  }

  private func attemptFallbackCandidate(
    _ candidate: HarnessFallbackCandidate, rank: Int,
    session: HarnessSession, cycle: HarnessAutoFallbackCycle
  ) async -> HarnessAutoFallbackRun? {
    let previousKind = session.kind
    let recovered = cycle.recovery != nil
    let needsVerify =
      candidate.kind == .claude && recovered
      && (candidate.kind != session.kind || session.process != .ready)
    let adapterGenBeforeSwitch = adapterConfigurationGenerations[candidate.kind] ?? 0
    let result = await switchSession(
      session,
      to: AutoSwitchTarget(
        candidate: candidate, trigger: cycle.reason.trigger,
        meta: cycle.reason.meta(recoveredFromWait: recovered, candidateRank: rank),
        budget: cycle.budget, recoveryGeneration: cycle.recovery?.generation,
        quotaVerifier: needsVerify
          ? makeQuotaVerifier(
            candidate, for: session, recoveryGeneration: cycle.recovery?.generation,
            adapterGeneration: adapterGenBeforeSwitch) : nil)
    )
    if recovered, result != .switched,
      (adapterConfigurationGenerations[candidate.kind] ?? 0) != adapterGenBeforeSwitch
    {
      return .aborted
    }
    switch result {
    case .switched:
      return .switched(
        candidate.kind == previousKind ? .modelSwitched(.quotaLimit) : .handedOff(.quotaLimit))
    case .notSelected:
      return nil
    case .failed(let message):
      session.fallbackCycle.failureReasons[candidate.key] = .switchFailed(
        detail:
          HarnessTextSanitizer.sanitizeErrorMessage(
            message, fallback: HarnessMessages.autoFallbackSwitchFailedReason))
      return nil
    case .aborted:
      return .aborted
    }
  }

  func exhaustedDetail(
    of session: HarnessSession,
    plan: HarnessSessionFallbackPlan,
    ledger: FallbackCycleLedger,
    reason: HarnessAutoFallbackReason?,
    previous: HarnessFallbackExhaustedDetail?
  ) -> HarnessFallbackExhaustedDetail {
    guard !plan.chain.isEmpty else {
      let current = evaluateCurrent(session, policy: plan.policy)
      return Self.exhaustedDetail(of: session, reason: plan.unavailability(of: current))
    }
    let evaluations = HarnessFallbackEvaluator.resolve(
      chain: plan.chain, policy: plan.policy, verifiedModels: ledger.verifiedModels
    ).evaluations
    let candidates = zip(plan.chain, evaluations).map { candidate, evaluation in
      let resolved: HarnessFallbackExhaustedCandidateReason
      if !plan.isDeferred(candidate.kind), let failure = ledger.failureReasons[candidate.key] {
        resolved = failure
      } else if plan.isDeferred(candidate.kind) || !evaluation.isLaunchable,
        let unavailability = plan.unavailability(of: evaluation)
      {
        resolved = unavailability
      } else if !plan.isDeferred(candidate.kind),
        let unidentified = ledger.unidentifiedReasons[candidate.key]
      {
        resolved = unidentified
      } else if ledger.isRuntimeExceeded(candidate) {
        resolved = .quotaExhausted(poolLabel: reason?.poolLabel, resetAtMs: reason?.resetAtMs)
      } else if let earlier = previous?.candidates.first(where: {
        $0.kind == candidate.kind && $0.model == candidate.model
      }) {
        resolved = earlier.reason
      } else {
        resolved = .quotaExhausted(poolLabel: nil, resetAtMs: nil)
      }
      return HarnessFallbackExhaustedCandidate(
        kind: candidate.kind, model: candidate.model, reason: resolved)
    }
    return HarnessFallbackExhaustedDetail(candidates: candidates)
  }
}

extension HarnessAutoFallbackReason {
  init(
    _ unavailability: HarnessFallbackExhaustedCandidateReason?, exceededResetAt: Date? = nil
  ) {
    switch unavailability {
    case .quotaExhausted(let poolLabel, let resetAtMs):
      self.init(
        trigger: .quotaExhausted, poolLabel: poolLabel, thresholdPercent: nil,
        resetAtMs: resetAtMs ?? exceededResetAt.map(\.millisSince1970))
    case .thresholdReached(let poolLabel, let percent, let resetAtMs):
      self.init(
        trigger: .thresholdReached, poolLabel: poolLabel, thresholdPercent: percent,
        resetAtMs: resetAtMs)
    case .poolReserved:
      self.init(trigger: .poolReserved, poolLabel: nil, thresholdPercent: nil, resetAtMs: nil)
    case .adapterUnavailable:
      self.init(
        trigger: .adapterUnavailable, poolLabel: nil, thresholdPercent: nil, resetAtMs: nil)
    case .manualRetryRequired, .switchFailed, nil:
      self.init(
        trigger: .quotaExhausted, poolLabel: nil, thresholdPercent: nil,
        resetAtMs: exceededResetAt.map(\.millisSince1970))
    }
  }
}
