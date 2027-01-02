import Foundation

struct HarnessSessionFallbackPlan {
  let policy: HarnessFallbackPolicyContext
  let chain: [HarnessFallbackCandidate]
  let defersAgyConnection: Bool

  var selectableChain: [HarnessFallbackCandidate] {
    chain.filter { !isDeferred($0.kind) }
  }

  func isDeferred(_ kind: HarnessAgentKind) -> Bool {
    defersAgyConnection && kind == .agy
  }

  func unavailability(
    of evaluation: HarnessCandidateEvaluation
  ) -> HarnessFallbackExhaustedCandidateReason? {
    if isDeferred(evaluation.kind) { return .adapterUnavailable }
    return HarnessFallbackExhaustedCandidateReason(
      evaluation: evaluation, threshold: policy.threshold)
  }

  func untried(
    in ledger: FallbackCycleLedger, including candidate: HarnessFallbackCandidate? = nil
  ) -> [HarnessFallbackCandidate] {
    selectableChain.filter {
      $0.key == candidate?.key
        || (!ledger.hasTried($0) && !ledger.isRuntimeExceeded($0)
          && ledger.unidentifiedReasons[$0.key] == nil)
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

extension HarnessHub {
  enum FallbackPhase {
    case launch
    case enteringRecovery
  }

  func fallbackLaunchContext()
    -> HarnessFallbackLaunchContext?
  {
    guard let launch = fallbackLaunchContextProvider?() else { return nil }
    guard let verified = verifiedModelChoice(for: .claude, validFor: probeSourceProvider?(.claude)),
      !verified.options.isEmpty
    else {
      return launch
    }
    return HarnessFallbackLaunchContext(
      config: launch.config, policy: launch.policy.overridingClaudeChoice(verified))
  }

  func sessionPlan(
    for session: HarnessSession, launch: HarnessFallbackLaunchContext,
    phase: FallbackPhase = .launch
  ) -> HarnessSessionFallbackPlan {
    var policy = launch.policy
    if session.kind == .claude, session.process == .ready, let connection = session.connection {
      let choice =
        verifiedModelChoice(for: .claude, validFor: connection.probeSource)
        ?? session.currentModelChoice
      policy.modelHints = HarnessQuotaModelHints(claudeChoice: choice)
    }
    let verified = session.fallbackCycle.verifiedAgyQuota
    if session.kind == .agy, session.process == .ready,
      let adapter = session.connection?.adapterCommand,
      let quota = recoveryServices.connectedAgyQuota
    {
      policy.quotasByKind[.agy] = quota(adapter, verified, session.fallbackCycle.verifiedAgyModel)
    } else if let verified {
      policy.quotasByKind[.agy] = verified.quota
    }
    let needsResumeTargetMatch =
      phase == .enteringRecovery || session.hasRecoveryTracking
      || (!session.isRoot && session.process == .none && session.agyResumeTarget != nil)
    return HarnessSessionFallbackPlan(
      policy: policy, chain: launch.config.globalFallbackPriority,
      defersAgyConnection: needsResumeTargetMatch && hasOutdatedAgyConnection(session))
  }

  private func hasOutdatedAgyConnection(_ session: HarnessSession) -> Bool {
    guard session.kind == .agy,
      let launched = session.connection?.adapterCommand ?? session.agyResumeTarget?.command,
      let resolveCurrent = recoveryServices.agyAdapterCommand
    else { return false }
    return resolveCurrent()?.inDirectory(cwd).hasSameTarget(as: launched) != true
  }

  func fallbackPlan(
    for session: HarnessSession, phase: FallbackPhase = .launch
  ) -> HarnessSessionFallbackPlan? {
    guard !session.autoFallbackDisabled, let launch = fallbackLaunchContext() else {
      return nil
    }
    let plan = sessionPlan(for: session, launch: launch, phase: phase)
    return plan.chain.isEmpty && !plan.defersAgyConnection ? nil : plan
  }

  func evaluateCurrent(
    _ session: HarnessSession, policy: HarnessFallbackPolicyContext
  ) -> HarnessCandidateEvaluation {
    HarnessFallbackEvaluator.evaluate(
      kind: session.kind, model: session.currentModel, policy: policy)
  }

  static func exhaustedDetail(
    of session: HarnessSession, reason: HarnessFallbackExhaustedCandidateReason?
  ) -> HarnessFallbackExhaustedDetail {
    HarnessFallbackExhaustedDetail(candidates: [
      HarnessFallbackExhaustedCandidate(
        kind: session.kind, model: session.currentModel,
        reason: reason ?? .quotaExhausted(poolLabel: nil, resetAtMs: nil))
    ])
  }
}
