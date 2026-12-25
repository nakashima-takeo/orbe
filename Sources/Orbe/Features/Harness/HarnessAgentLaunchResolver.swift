import Foundation

struct HarnessAgentLaunchRequest: Equatable, Sendable {
  let explicitKind: HarnessAgentKind?
  let explicitModel: String?
  let effectiveChain: [HarnessFallbackCandidate]
  let roleSpecificChain: [HarnessFallbackCandidate]
  let callerKind: HarnessAgentKind
  let callerModel: String?
  let lastManualModel: String?
  let policy: HarnessFallbackPolicyContext?
}

struct HarnessAgentLaunchTarget: Equatable, Sendable {
  let kind: HarnessAgentKind
  let model: String?
  let initialModelMode: HarnessACPInitialModelMode
  let assigned: Bool
  let autoFallbackDisabled: Bool
}

enum HarnessAgentLaunchResolution: Equatable, Sendable {
  case launch(HarnessAgentLaunchTarget)
  case needsModelProbe(kind: HarnessAgentKind)
  case allFallbackCandidatesUnavailable(HarnessChainResolution)
  case explicitModelInvalid(kind: HarnessAgentKind, requested: String, availableModels: [String])
  case explicitModelOptionsUnavailable(kind: HarnessAgentKind, requested: String)
  case explicitTargetUnavailable(HarnessCandidateEvaluation)
}

extension HarnessFallbackResolver {
  static func resolveAgentLaunch(
    _ request: HarnessAgentLaunchRequest,
    modelOptions: (HarnessAgentKind) -> [String],
    didProbeModelOptions: Bool
  ) -> HarnessAgentLaunchResolution {
    let kind: HarnessAgentKind
    let model: String?
    let mode: HarnessACPInitialModelMode
    switch (request.explicitKind, request.explicitModel) {
    case (nil, nil):
      return resolveFromPriority(request)
    case (let explicitKind, let explicitModel?):
      kind = explicitKind ?? request.roleSpecificChain.first?.kind ?? request.callerKind
      model = explicitModel
      mode = .required
    case (let explicitKind?, nil):
      kind = explicitKind
      if let ranked = request.effectiveChain.first(where: { $0.kind == explicitKind }) {
        model = ranked.model
        mode = .required
      } else {
        model = request.lastManualModel
        mode = .fallbackToCurrent
      }
    }
    let evaluation = request.policy.map {
      HarnessFallbackEvaluator.evaluate(kind: kind, model: model, policy: $0)
    }
    if let evaluation, !evaluation.isAdapterAvailable {
      return .explicitTargetUnavailable(evaluation)
    }
    if let explicitModel = request.explicitModel {
      let options = modelOptions(kind)
      guard HarnessIdentifier.isValidModelName(explicitModel) else {
        return .explicitModelInvalid(
          kind: kind, requested: explicitModel, availableModels: options)
      }
      if options.isEmpty {
        return didProbeModelOptions
          ? .explicitModelOptionsUnavailable(kind: kind, requested: explicitModel)
          : .needsModelProbe(kind: kind)
      }
      guard options.contains(explicitModel) else {
        return .explicitModelInvalid(
          kind: kind, requested: explicitModel, availableModels: options)
      }
    }
    if let evaluation, !evaluation.isLaunchable {
      return .explicitTargetUnavailable(evaluation)
    }
    return .launch(
      HarnessAgentLaunchTarget(
        kind: kind, model: model, initialModelMode: mode, assigned: true,
        autoFallbackDisabled: true))
  }

  private static func resolveFromPriority(
    _ request: HarnessAgentLaunchRequest
  ) -> HarnessAgentLaunchResolution {
    guard !request.effectiveChain.isEmpty, let policy = request.policy else {
      return .launch(
        HarnessAgentLaunchTarget(
          kind: request.callerKind, model: request.callerModel,
          initialModelMode: .fallbackToCurrent, assigned: false, autoFallbackDisabled: false))
    }
    let resolution = HarnessFallbackEvaluator.resolve(chain: request.effectiveChain, policy: policy)
    guard let selected = resolution.selected else {
      return .allFallbackCandidatesUnavailable(resolution)
    }
    return .launch(
      HarnessAgentLaunchTarget(
        kind: selected.kind, model: selected.model, initialModelMode: .required, assigned: true,
        autoFallbackDisabled: false))
  }
}
