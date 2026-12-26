import Foundation

struct HarnessSessionFallbackPlan {
  let launch: HarnessFallbackLaunchContext
  let chain: [HarnessFallbackCandidate]

  var policy: HarnessFallbackPolicyContext { launch.policy }

  func overridingClaudeChoice(_ choice: HarnessModelChoice?) -> Self {
    guard let choice, !choice.options.isEmpty else { return self }
    return HarnessSessionFallbackPlan(
      launch: HarnessFallbackLaunchContext(
        config: launch.config,
        workspaceId: launch.workspaceId,
        policy: launch.policy.overridingClaudeChoice(choice)),
      chain: chain)
  }
}

enum HarnessFallbackSelection: Equatable {
  case stayCurrent
  case candidate(HarnessFallbackCandidate, rank: Int)
  case exhausted
}

enum HarnessAutoFallbackRun: Equatable {
  case switched(HarnessMessages.AutoFallbackContinuation)
  case stayCurrent
  case exhausted(HarnessFallbackExhaustedDetail)
  case unavailable
  case aborted
}

struct HarnessAutoFallbackCycle {
  let reason: HarnessAutoFallbackReason
  let budget: ActiveTurnBudget?
  let allowCurrent: Bool
  var recovery: Recovery?

  struct Recovery {
    let generation: UInt64
    let previous: HarnessFallbackExhaustedDetail?
    let claudeVerified: Bool
  }
}

extension HarnessHub {
  func fallbackPlan(for session: HarnessSession) -> HarnessSessionFallbackPlan? {
    guard !session.autoFallbackDisabled, let launch = fallbackLaunchContextProvider?() else {
      return nil
    }
    let chain: [HarnessFallbackCandidate]
    if let role = session.role {
      chain =
        launch.config.resolveRoleFallbackPriority(for: role, workspaceId: launch.workspaceId)
        .effectiveChain
    } else {
      chain = launch.config.resolveGlobalFallbackPriority(workspaceId: launch.workspaceId).effective
    }
    return chain.isEmpty ? nil : HarnessSessionFallbackPlan(launch: launch, chain: chain)
  }

  func effectiveFallbackPlan(for session: HarnessSession) -> HarnessSessionFallbackPlan? {
    fallbackPlan(for: session)?.overridingClaudeChoice(session.fallbackCycle.verifiedClaudeChoice)
  }

  func evaluateCurrent(
    _ session: HarnessSession, policy: HarnessFallbackPolicyContext
  ) -> HarnessCandidateEvaluation {
    HarnessFallbackEvaluator.evaluate(
      kind: session.kind, model: session.currentModel, policy: policy)
  }

  func selectFallbackCandidate(
    _ session: HarnessSession, plan: HarnessSessionFallbackPlan, allowCurrent: Bool
  ) -> HarnessFallbackSelection {
    let ledger = session.fallbackCycle
    let untried = plan.chain.filter { !ledger.hasTried($0) && !ledger.isRuntimeExceeded($0) }
    let resolution = HarnessFallbackEvaluator.resolve(chain: untried, policy: plan.policy)
    func pick(_ index: Int) -> HarnessFallbackSelection {
      let candidate = untried[index]
      if session.process == .ready, candidate.kind == session.kind,
        candidate.model == session.currentModel
      {
        return .stayCurrent
      }
      return .candidate(candidate, rank: (plan.chain.firstIndex(of: candidate) ?? index) + 1)
    }
    if let index = resolution.selectedIndex, resolution.evaluations[index].isUsable {
      return pick(index)
    }
    if allowCurrent, evaluateCurrent(session, policy: plan.policy).isLaunchable {
      return .stayCurrent
    }
    if let index = resolution.selectedIndex { return pick(index) }
    return .exhausted
  }

  func autoFallbackBeforeTurn(_ session: HarnessSession) async -> HarnessPreTurnFallbackOutcome {
    guard !closing, !session.stopped, let launch = fallbackLaunchContextProvider?() else {
      return .proceed
    }
    let current = evaluateCurrent(session, policy: launch.policy)
    if current.isUsable { return .proceed }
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
    let run = await runAutoFallbackCycle(
      session, HarnessAutoFallbackCycle(reason: reason, budget: nil, allowCurrent: true),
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
  ) async -> HarnessTurnQuotaHandling {
    guard !closing, !session.stopped, case .quotaExceeded(let exceeded) = failure.kind,
      let plan = fallbackPlan(for: session)
    else { return .notApplicable }
    let reason = HarnessAutoFallbackReason(
      evaluation: evaluateCurrent(session, policy: plan.policy), threshold: plan.policy.threshold,
      exceededResetAt: exceeded.resetsAt)
    session.fallbackCycle.markRuntimeExceeded(kind: session.kind, model: session.currentModel)
    let turnState = session.turn
    let run = await runAutoFallbackCycle(
      session, HarnessAutoFallbackCycle(reason: reason, budget: budget, allowCurrent: false),
      isValid: { turnState?.cancelled == nil && turnState?.forcedFailureReason == nil })
    switch run {
    case .switched(let continuation):
      return .continuePrompt(Self.continuationPrompt(budget: budget, continuation: continuation))
    case .stayCurrent, .unavailable, .aborted:
      return .notApplicable
    case .exhausted(let detail):
      session.fallbackCycle = FallbackCycleLedger()
      guard detail.hasRecoverableQuotaCandidate else {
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

  static func continuationPrompt(
    budget: ActiveTurnBudget, continuation: HarnessMessages.AutoFallbackContinuation
  ) -> String {
    budget.hasProgress
      ? HarnessMessages.autoFallbackContinuePrompt(
        continuation, originalDeliveries: budget.originalDeliveries)
      : HarnessMessages.formatTurnPrompt(budget.originalDeliveries)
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
      guard let plan = effectiveFallbackPlan(for: session) else { return .unavailable }
      switch selectFallbackCandidate(session, plan: plan, allowCurrent: cycle.allowCurrent) {
      case .stayCurrent:
        return .stayCurrent
      case .exhausted:
        return .exhausted(
          Self.exhaustedDetail(
            chain: plan.chain, policy: plan.policy, ledger: session.fallbackCycle,
            reason: reason, previous: cycle.recovery?.previous))
      case .candidate(let candidate, let rank):
        let evaluation = HarnessFallbackEvaluator.evaluate(
          kind: candidate.kind, model: candidate.model, policy: plan.policy)
        let needsVerify =
          candidate.kind == .claude && cycle.recovery?.claudeVerified == false
          && (candidate.kind != session.kind || session.process != .ready)
        let previousKind = session.kind
        let result = await switchSession(
          session,
          to: AutoSwitchTarget(
            candidate: candidate, trigger: reason.trigger,
            meta: reason.meta(recoveredFromWait: recovered, candidateRank: rank),
            budget: cycle.budget, recoveryGeneration: cycle.recovery?.generation,
            verifyQuota: needsVerify
              ? makeQuotaVerifier(
                candidate, for: session, recoveryGeneration: cycle.recovery?.generation,
                requiresPlan: evaluation.isUsable) : nil))
        switch result {
        case .switched:
          return .switched(candidate.kind == previousKind ? .modelSwitched : .handedOff)
        case .quotaStillExhausted:
          session.fallbackCycle.markRuntimeExceeded(kind: candidate.kind, model: candidate.model)
        case .failed(let message):
          session.fallbackCycle.switchFailuresByCandidate[candidate] =
            HarnessTextSanitizer.sanitizeErrorMessage(
              message, fallback: HarnessMessages.autoFallbackSwitchFailedReason)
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
    let candidates = chain.map { candidate in
      let evaluation = HarnessFallbackEvaluator.evaluate(
        kind: candidate.kind, model: candidate.model, policy: policy)
      let resolved: HarnessFallbackExhaustedCandidateReason
      if let message = ledger.switchFailuresByCandidate[candidate] {
        resolved = .switchFailed(detail: message)
      } else if let fromEvaluation = HarnessFallbackExhaustedCandidateReason(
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
