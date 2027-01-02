import Foundation

struct HarnessSessionFallbackPlan {
  let launch: HarnessFallbackLaunchContext
  let chain: [HarnessFallbackCandidate]

  var policy: HarnessFallbackPolicyContext { launch.policy }

  func untried(
    in ledger: FallbackCycleLedger, including candidate: HarnessFallbackCandidate? = nil
  ) -> [HarnessFallbackCandidate] {
    chain.filter {
      $0.key == candidate?.key || (!ledger.hasTried($0) && !ledger.isRuntimeExceeded($0))
    }
  }

  func verify(
    _ candidate: HarnessFallbackCandidate, model: String?, ledger: inout FallbackCycleLedger
  ) -> HarnessQuotaVerificationResult {
    var verifiedModels = ledger.verifiedModels
    verifiedModels.updateValue(model, forKey: candidate.key)
    let resolution = HarnessFallbackEvaluator.resolve(
      chain: untried(in: ledger, including: candidate),
      policy: policy, verifiedModels: verifiedModels)
    if resolution.selected?.key == candidate.key { return .verified }
    guard let index = resolution.chain.firstIndex(where: { $0.key == candidate.key }) else {
      return .notSelected
    }
    let evaluation = resolution.evaluations[index]
    if evaluation.isLaunchable, let preferred = resolution.selected {
      if ledger.recordYield(from: candidate.key, to: preferred.key, model: model) {
        return .notSelected
      }
      if evaluation.isUsable { return .verified }
    }
    ledger.recordUnavailability(
      of: candidate.key, evaluation: evaluation, threshold: policy.threshold)
    return .notSelected
  }
}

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
  let budget: ActiveTurnBudget?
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
  func fallbackLaunchContext() -> HarnessFallbackLaunchContext? {
    guard let launch = fallbackLaunchContextProvider?() else { return nil }
    guard let verified = verifiedModelChoice(for: .claude), !verified.options.isEmpty else {
      return launch
    }
    return HarnessFallbackLaunchContext(
      config: launch.config, policy: launch.policy.overridingClaudeChoice(verified))
  }

  func fallbackPlan(for session: HarnessSession) -> HarnessSessionFallbackPlan? {
    guard !session.autoFallbackDisabled, let launch = fallbackLaunchContext() else {
      return nil
    }
    let chain = launch.config.globalFallbackPriority
    return chain.isEmpty ? nil : HarnessSessionFallbackPlan(launch: launch, chain: chain)
  }

  func evaluateCurrent(
    _ session: HarnessSession, policy: HarnessFallbackPolicyContext
  ) -> HarnessCandidateEvaluation {
    HarnessFallbackEvaluator.evaluate(
      kind: session.kind, model: session.currentModel, policy: policy)
  }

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
    if session.currentModelRevision == cycle.initialModelRevision,
      let allowed = cycle.allowedCurrent, session.kind == allowed.kind,
      session.currentModel == allowed.model,
      evaluateCurrent(session, policy: plan.policy).isLaunchable
    {
      return .stayCurrent
    }
    if let index = resolution.selectedIndex { return pick(index) }
    return .exhausted
  }

  func autoFallbackBeforeTurn(_ session: HarnessSession) async -> HarnessPreTurnOutcome {
    guard !closing, !session.stopped, let launch = fallbackLaunchContext() else {
      return .proceed
    }
    let current = evaluateCurrent(session, policy: launch.policy)
    if current.isUsable { return .proceed }
    if current.isLaunchable,
      session.inbox.first(where: \.startsTurn)?.recoveredConnectionToken == session.connectionToken
    {
      return .proceed
    }
    if session.autoFallbackDisabled {
      guard !current.isLaunchable else { return .proceed }
      let reason =
        HarnessFallbackExhaustedCandidateReason(
          evaluation: current, threshold: launch.policy.threshold)
        ?? .quotaExhausted(poolLabel: nil, resetAtMs: nil)
      let detail = HarnessFallbackExhaustedDetail(candidates: [
        HarnessFallbackExhaustedCandidate(
          kind: session.kind, model: session.currentModel, reason: reason)
      ])
      stopUndeliveredExhausted(
        session, detail: detail,
        childFailureReason: HarnessMessages.fallbackDisabledUnavailableReason)
      return .handled
    }
    guard let plan = fallbackPlan(for: session) else { return .proceed }
    let reason = HarnessAutoFallbackReason(evaluation: current, threshold: plan.policy.threshold)
    let allowedCurrent =
      current.isLaunchable
      ? HarnessAutoFallbackCycle.AllowedCurrent(kind: session.kind, model: session.currentModel)
      : nil
    let run = await runAutoFallbackCycle(
      session,
      HarnessAutoFallbackCycle(
        reason: reason, budget: nil, allowedCurrent: allowedCurrent,
        initialModelRevision: session.currentModelRevision),
      isValid: { session.hasStartingInbox })
    switch run {
    case .switched:
      return .handled
    case .stayCurrent, .unavailable:
      return .proceed
    case .aborted:
      session.fallbackCycle = FallbackCycleLedger()
      return .handled
    case .exhausted(let detail):
      settleUndeliveredExhaustion(session, detail: detail, reason: reason)
      return .handled
    }
  }

  func handleTurnQuotaExceeded(
    _ session: HarnessSession, failure: HarnessTurnFailure, budget: ActiveTurnBudget
  ) async -> HarnessTurnHandling {
    guard !closing, !session.stopped, case .quotaExceeded(let exceeded) = failure.kind,
      let plan = fallbackPlan(for: session)
    else { return .notApplicable }
    let reason = HarnessAutoFallbackReason(
      evaluation: evaluateCurrent(session, policy: plan.policy), threshold: plan.policy.threshold,
      exceededResetAt: exceeded.resetsAt)
    session.fallbackCycle.markRuntimeExceeded(kind: session.kind, model: session.currentModel)
    let turnState = session.turn
    let run = await runAutoFallbackCycle(
      session,
      HarnessAutoFallbackCycle(
        reason: reason, budget: budget, allowedCurrent: nil,
        initialModelRevision: session.currentModelRevision),
      isValid: { turnState?.cancelled == nil && turnState?.forcedFailureReason == nil })
    switch run {
    case .switched(let continuation):
      return .continueTurn(continuation)
    case .stayCurrent, .unavailable, .aborted:
      return .notApplicable
    case .exhausted(let detail):
      session.fallbackCycle = FallbackCycleLedger()
      guard detail.hasRecoverableQuotaCandidate, !hasInputReservedForNextTurnModel(session) else {
        return .finish(
          .failed(
            HarnessTurnFailure(
              message: HarnessMessages.fallbackExhaustedStopReason,
              kind: .fallbackExhausted(detail))))
      }
      enterRecoveryWait(session, detail: detail, reason: reason, budget: budget, plan: plan)
      return .suspended
    }
  }

  func runAutoFallbackCycle(
    _ session: HarnessSession,
    _ cycle: HarnessAutoFallbackCycle,
    isValid: () -> Bool
  ) async -> HarnessAutoFallbackRun {
    let reason = cycle.reason
    let recovered = cycle.recovery != nil
    while true {
      guard !closing, !session.stopped, isValid() else { return .aborted }
      if isApprovalPolicySwitching {
        await waitForApprovalPolicySwitchToFinish()
        continue
      }
      guard let plan = fallbackPlan(for: session) else { return .unavailable }
      switch selectFallbackCandidate(session, plan: plan, cycle: cycle) {
      case .stayCurrent:
        return .stayCurrent
      case .exhausted:
        return .exhausted(
          Self.exhaustedDetail(
            chain: plan.chain, policy: plan.policy, ledger: session.fallbackCycle,
            reason: reason, previous: cycle.recovery?.previous))
      case .candidate(let candidate, let rank):
        let needsVerify =
          candidate.kind == .claude && recovered
          && (candidate.kind != session.kind || session.process != .ready)
        let previousKind = session.kind
        let adapterGenBeforeSwitch = adapterConfigurationGenerations[candidate.kind] ?? 0
        let result = await switchSession(
          session,
          to: AutoSwitchTarget(
            candidate: candidate, trigger: reason.trigger,
            meta: reason.meta(recoveredFromWait: recovered, candidateRank: rank),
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
          continue
        case .failed(let message):
          session.fallbackCycle.failureReasons[candidate.key] = .switchFailed(
            detail:
              HarnessTextSanitizer.sanitizeErrorMessage(
                message, fallback: HarnessMessages.autoFallbackSwitchFailedReason))
        case .aborted:
          return .aborted
        }
      }
    }
  }

  static func exhaustedDetail(
    chain: [HarnessFallbackCandidate],
    policy: HarnessFallbackPolicyContext,
    ledger: FallbackCycleLedger,
    reason: HarnessAutoFallbackReason?,
    previous: HarnessFallbackExhaustedDetail?
  ) -> HarnessFallbackExhaustedDetail {
    let evaluations = HarnessFallbackEvaluator.resolve(
      chain: chain, policy: policy, verifiedModels: ledger.verifiedModels
    ).evaluations
    let candidates = zip(chain, evaluations).map { candidate, evaluation in
      let resolved: HarnessFallbackExhaustedCandidateReason
      if let failure = ledger.failureReasons[candidate.key] {
        resolved = failure
      } else if !evaluation.isLaunchable,
        let fromEvaluation = HarnessFallbackExhaustedCandidateReason(
          evaluation: evaluation, threshold: policy.threshold)
      {
        resolved = fromEvaluation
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
    evaluation: HarnessCandidateEvaluation,
    threshold: HarnessFallbackThreshold,
    exceededResetAt: Date? = nil
  ) {
    switch HarnessFallbackExhaustedCandidateReason(evaluation: evaluation, threshold: threshold) {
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
    case .switchFailed, nil:
      self.init(
        trigger: .quotaExhausted, poolLabel: nil, thresholdPercent: nil,
        resetAtMs: exceededResetAt.map(\.millisSince1970))
    }
  }
}
