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

extension HarnessHub {
  func fallbackLaunchContext() -> HarnessFallbackLaunchContext? {
    guard let launch = fallbackLaunchContextProvider?() else { return nil }
    guard let verified = verifiedModelChoice(for: .claude), !verified.options.isEmpty else {
      return launch
    }
    return HarnessFallbackLaunchContext(
      config: launch.config, policy: launch.policy.overridingClaudeChoice(verified))
  }

  func sessionPlan(
    for session: HarnessSession, launch: HarnessFallbackLaunchContext,
    entersRecovery: Bool = false
  ) -> HarnessSessionFallbackPlan {
    var policy = launch.policy
    if let verified = session.fallbackCycle.verifiedAgyQuota {
      policy.quotasByKind[.agy] = verified
    }
    return HarnessSessionFallbackPlan(
      policy: policy, chain: launch.config.globalFallbackPriority,
      defersAgyConnection: (entersRecovery || session.isResumingFromRecovery)
        && hasOutdatedAgyConnection(session))
  }

  private func hasOutdatedAgyConnection(_ session: HarnessSession) -> Bool {
    guard session.kind == .agy,
      let launched = session.connection?.adapterCommand ?? session.agyResumeTarget?.command,
      let resolveCurrent = recoveryServices.agyAdapterCommand
    else { return false }
    return resolveCurrent()?.inDirectory(cwd).hasSameTarget(as: launched) != true
  }

  func fallbackPlan(
    for session: HarnessSession, entersRecovery: Bool = false
  ) -> HarnessSessionFallbackPlan? {
    guard !session.autoFallbackDisabled, let launch = fallbackLaunchContext() else {
      return nil
    }
    let plan = sessionPlan(for: session, launch: launch, entersRecovery: entersRecovery)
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
