import Foundation

struct HarnessJobLaunchRequest: Equatable, Sendable {
  let explicitKind: HarnessAgentKind?
  let explicitModel: String?
  let explicitEffort: String?
  let globalChain: [HarnessFallbackCandidate]
  let fallbackKind: HarnessAgentKind
  let fallbackModel: String?
  let lastManualModel: String?
  let policy: HarnessFallbackPolicyContext
}

struct HarnessJobLaunchTarget: Equatable, Sendable {
  let kind: HarnessAgentKind
  let model: String?
  let initialModelMode: HarnessACPInitialModelMode
  var effort: HarnessEffortChoice?
  let autoFallbackDisabled: Bool
}

enum HarnessJobLaunchResolution: Equatable, Sendable {
  case launch(HarnessJobLaunchTarget)
  case needsModelProbe(kind: HarnessAgentKind, condition: HarnessModelProbeCondition)
  case allFallbackCandidatesUnavailable(HarnessChainResolution)
  case explicitModelInvalid(kind: HarnessAgentKind, requested: String, availableModels: [String])
  case explicitModelOptionsUnavailable(kind: HarnessAgentKind, requested: String)
  case explicitEffortUnavailable(HarnessUnavailableEffort)
  case explicitTargetUnavailable(HarnessCandidateEvaluation)
}

extension HarnessFallbackResolver {
  static func resolveJobLaunch(
    _ request: HarnessJobLaunchRequest,
    modelOptions: (HarnessAgentKind) -> HarnessModelCatalogResolvedOptions,
    effortCandidates: (HarnessAgentKind, String) -> HarnessEffortCandidates?,
    probe: HarnessModelProbeResult?
  ) -> HarnessJobLaunchResolution {
    guard let kind = request.explicitKind else { return resolveFromPriority(request) }
    let ranked = request.globalChain.first { $0.kind == kind }
    let requiredModel = request.explicitModel ?? ranked?.model
    let model = requiredModel ?? request.lastManualModel
    let resolved = modelOptions(kind).applying(probe)
    let evaluation = HarnessFallbackEvaluator.evaluate(
      kind: kind, model: model, policy: request.policy.resolving(kind, with: resolved))
    guard evaluation.isAdapterAvailable else { return .explicitTargetUnavailable(evaluation) }
    var effort: HarnessEffortChoice?
    if let requested = request.explicitModel {
      let options = resolved.modelNames
      guard HarnessIdentifier.isValidModelName(requested) else {
        return .explicitModelInvalid(kind: kind, requested: requested, availableModels: options)
      }
      if options.isEmpty {
        if let condition = modelProbeConditionForEmptyOptions(
          kind: kind, explicitEffort: request.explicitEffort,
          adapterStatuses: request.policy.adapterStatuses, probe: probe)
        {
          return .needsModelProbe(kind: kind, condition: condition)
        }
        return .explicitModelOptionsUnavailable(kind: kind, requested: requested)
      }
      guard options.contains(requested) else {
        return .explicitModelInvalid(kind: kind, requested: requested, availableModels: options)
      }
      effort = request.explicitEffort.map {
        HarnessEffortChoice(kind: kind, model: requested, effort: $0, isRequired: true)
      }
      let check = effort?.launchCheck(
        candidates: effortCandidates(kind, requested),
        adapterStatuses: request.policy.adapterStatuses, probe: probe)
      switch check {
      case .usable, nil: break
      case .needsProbe: return .needsModelProbe(kind: kind, condition: .always)
      case .unavailable(let unavailable): return .explicitEffortUnavailable(unavailable)
      }
    }
    guard evaluation.isLaunchable else { return .explicitTargetUnavailable(evaluation) }
    return .launch(
      HarnessJobLaunchTarget(
        kind: kind, model: model,
        initialModelMode: requiredModel != nil ? .required : .fallbackToCurrent,
        effort: effort, autoFallbackDisabled: true))
  }

  private static func resolveFromPriority(
    _ request: HarnessJobLaunchRequest
  ) -> HarnessJobLaunchResolution {
    guard !request.globalChain.isEmpty else {
      let evaluation = HarnessFallbackEvaluator.evaluate(
        kind: request.fallbackKind, model: request.fallbackModel, policy: request.policy)
      if evaluation.requiresManualRetry {
        return .explicitTargetUnavailable(evaluation)
      }
      return .launch(
        HarnessJobLaunchTarget(
          kind: request.fallbackKind, model: request.fallbackModel,
          initialModelMode: .fallbackToCurrent, autoFallbackDisabled: false))
    }
    let resolution = HarnessFallbackEvaluator.resolve(
      chain: request.globalChain, policy: request.policy)
    guard let selected = resolution.selected else {
      return .allFallbackCandidatesUnavailable(resolution)
    }
    return .launch(
      HarnessJobLaunchTarget(
        kind: selected.kind, model: selected.model, initialModelMode: .required,
        autoFallbackDisabled: false))
  }
}
