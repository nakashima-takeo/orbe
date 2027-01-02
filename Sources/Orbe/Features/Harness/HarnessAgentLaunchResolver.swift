import Foundation

struct HarnessAgentLaunchRequest: Equatable, Sendable {
  let explicitKind: HarnessAgentKind?
  let explicitModel: String?
  let explicitEffort: String?
  let globalChain: [HarnessFallbackCandidate]
  let callerKind: HarnessAgentKind
  let callerModel: String?
  let lastManualModel: String?
  let policy: HarnessFallbackPolicyContext?
}

struct HarnessAgentPreferredTarget: Equatable, Sendable {
  let kind: HarnessAgentKind
  let model: String?
  var effort: HarnessEffortChoice?

  func matches(_ candidate: HarnessFallbackCandidate) -> Bool {
    candidate.kind == kind && candidate.model == model
  }
}

struct HarnessAgentLaunchTarget: Equatable, Sendable {
  let kind: HarnessAgentKind
  let model: String?
  let initialModelMode: HarnessACPInitialModelMode
  var effort: HarnessEffortChoice?
  let assigned: Bool
  let explicitlySpecified: Bool
  let fallbackFrom: HarnessAgentPreferredTarget?
}

enum HarnessAgentLaunchResolution: Equatable, Sendable {
  case launch(HarnessAgentLaunchTarget)
  case needsModelProbe(kind: HarnessAgentKind, condition: HarnessModelProbeCondition)
  case allFallbackCandidatesUnavailable(
    evaluations: [HarnessCandidateEvaluation], explicitOnly: Bool,
    probeFailure: HarnessAgentPreferredTarget?)
  case explicitModelInvalid(kind: HarnessAgentKind, requested: String, availableModels: [String])
  case explicitModelOptionsUnavailable(kind: HarnessAgentKind, requested: String)
  case explicitEffortUnavailable(HarnessUnavailableEffort)
}

extension HarnessFallbackResolver {
  static func resolveAgentLaunch(
    _ request: HarnessAgentLaunchRequest,
    modelOptions: (HarnessAgentKind) -> HarnessModelCatalogResolvedOptions,
    effortCandidates: (HarnessAgentKind, String) -> HarnessEffortCandidates?,
    probe: HarnessModelProbeResult?
  ) -> HarnessAgentLaunchResolution {
    guard let (preferred, mode) = preferredTarget(of: request) else {
      return resolveFromPriority(request)
    }
    let kind = preferred.kind
    let resolved = modelOptions(kind).applying(probe)
    let policy = request.policy?.resolving(kind, with: resolved)
    if let requested = request.explicitModel, !HarnessIdentifier.isValidModelName(requested) {
      return .explicitModelInvalid(
        kind: kind, requested: requested, availableModels: resolved.modelNames)
    }
    let evaluation = policy.map {
      HarnessFallbackEvaluator.evaluate(kind: preferred.kind, model: preferred.model, policy: $0)
    }
    let unregisteredModel =
      request.globalChain.contains(where: preferred.matches) ? nil : request.explicitModel
    let options = unregisteredModel == nil ? [] : resolved.modelNames
    if let requested = unregisteredModel, evaluation?.isAdapterAvailable != false, !options.isEmpty,
      !options.contains(requested)
    {
      return .explicitModelInvalid(kind: kind, requested: requested, availableModels: options)
    }
    if let effort = preferred.effort {
      let check = effort.launchCheck(
        candidates: effortCandidates(effort.kind, effort.model),
        adapterStatuses: request.policy?.adapterStatuses, probe: probe)
      switch check {
      case .usable: break
      case .needsProbe: return .needsModelProbe(kind: effort.kind, condition: .always)
      case .unavailable(let unavailable): return .explicitEffortUnavailable(unavailable)
      }
    }
    let remaining = request.globalChain.filter { !preferred.matches($0) }
    let remainingResolution = policy.map {
      HarnessFallbackEvaluator.resolve(chain: remaining, policy: $0)
    }
    if let evaluation, let remainingResolution,
      let fallback = fallbackForUnavailableTarget(
        preferred, evaluation: evaluation, remaining: remainingResolution,
        explicitOnly: request.globalChain.isEmpty)
    {
      return fallback
    }
    if let requested = unregisteredModel, options.isEmpty {
      if let condition = modelProbeConditionForEmptyOptions(
        kind: preferred.kind, explicitEffort: request.explicitEffort,
        adapterStatuses: request.policy?.adapterStatuses, probe: probe)
      {
        return .needsModelProbe(kind: preferred.kind, condition: condition)
      }
      return resolveAfterProbeFailure(
        preferred: preferred, requested: requested, remaining: remainingResolution)
    }
    return .launch(
      HarnessAgentLaunchTarget(
        kind: preferred.kind, model: preferred.model, initialModelMode: mode,
        effort: preferred.effort, assigned: true, explicitlySpecified: true, fallbackFrom: nil))
  }

  private static func fallbackForUnavailableTarget(
    _ preferred: HarnessAgentPreferredTarget, evaluation: HarnessCandidateEvaluation,
    remaining: HarnessChainResolution, explicitOnly: Bool
  ) -> HarnessAgentLaunchResolution? {
    if evaluation.isUsable || (evaluation.canFallbackToOverage && !remaining.isPlanSelected) {
      return nil
    }
    guard let selected = remaining.selected else {
      return .allFallbackCandidatesUnavailable(
        evaluations: [evaluation] + remaining.evaluations, explicitOnly: explicitOnly,
        probeFailure: nil)
    }
    return .launch(.fallback(to: selected, from: preferred))
  }

  private static func resolveAfterProbeFailure(
    preferred: HarnessAgentPreferredTarget, requested: String, remaining: HarnessChainResolution?
  ) -> HarnessAgentLaunchResolution {
    if let selected = remaining?.selected {
      return .launch(.fallback(to: selected, from: preferred))
    }
    guard let remaining, !remaining.evaluations.isEmpty else {
      return .explicitModelOptionsUnavailable(kind: preferred.kind, requested: requested)
    }
    return .allFallbackCandidatesUnavailable(
      evaluations: remaining.evaluations, explicitOnly: false, probeFailure: preferred)
  }

  private static func preferredTarget(
    of request: HarnessAgentLaunchRequest
  ) -> (HarnessAgentPreferredTarget, HarnessACPInitialModelMode)? {
    if let model = request.explicitModel {
      let kind = request.explicitKind ?? request.callerKind
      let effort = request.explicitEffort.map {
        HarnessEffortChoice(kind: kind, model: model, effort: $0, isRequired: true)
      }
      return (HarnessAgentPreferredTarget(kind: kind, model: model, effort: effort), .required)
    }
    guard let kind = request.explicitKind else { return nil }
    if let ranked = request.globalChain.first(where: { $0.kind == kind }) {
      return (HarnessAgentPreferredTarget(kind: kind, model: ranked.model), .required)
    }
    return (
      HarnessAgentPreferredTarget(kind: kind, model: request.lastManualModel), .fallbackToCurrent
    )
  }

  private static func resolveFromPriority(
    _ request: HarnessAgentLaunchRequest
  ) -> HarnessAgentLaunchResolution {
    let inheritCaller = HarnessAgentLaunchTarget(
      kind: request.callerKind, model: request.callerModel,
      initialModelMode: .fallbackToCurrent, assigned: false, explicitlySpecified: false,
      fallbackFrom: nil)
    guard let policy = request.policy else { return .launch(inheritCaller) }
    guard !request.globalChain.isEmpty else {
      let evaluation = HarnessFallbackEvaluator.evaluate(
        kind: request.callerKind, model: request.callerModel, policy: policy)
      if evaluation.requiresManualRetry {
        return .allFallbackCandidatesUnavailable(
          evaluations: [evaluation], explicitOnly: true, probeFailure: nil)
      }
      return .launch(inheritCaller)
    }
    let resolution = HarnessFallbackEvaluator.resolve(chain: request.globalChain, policy: policy)
    guard let selected = resolution.selected else {
      return .allFallbackCandidatesUnavailable(
        evaluations: resolution.evaluations, explicitOnly: false, probeFailure: nil)
    }
    return .launch(.fallback(to: selected, from: nil))
  }
}

extension HarnessAgentLaunchTarget {
  fileprivate static func fallback(
    to candidate: HarnessFallbackCandidate, from preferred: HarnessAgentPreferredTarget?
  ) -> Self {
    HarnessAgentLaunchTarget(
      kind: candidate.kind, model: candidate.model, initialModelMode: .required, assigned: true,
      explicitlySpecified: false, fallbackFrom: preferred)
  }
}
