import Foundation

struct HarnessWorkspaceInspection {
  let settings: EffectiveSettings
  let environment: HarnessDraftEnvironment
  let config: HarnessConfigSnapshot
  let policy: HarnessFallbackPolicyContext

  @MainActor
  static func make(
    settings: EffectiveSettings,
    runtime: HarnessRuntime,
    adapterStatuses: [HarnessAgentKind: HarnessAdapterStatus], workspaceId: UUID? = nil,
    cwd: String? = nil
  ) -> Self {
    Self(
      settings: settings,
      environment: HarnessDraftEnvironment(adapterStatuses: adapterStatuses),
      config: runtime.configStore.snapshot(),
      policy: runtime.fallbackPolicyContext(
        settings: settings, adapterStatuses: adapterStatuses, workspaceId: workspaceId, cwd: cwd))
  }

  var approvalPolicy: HarnessApprovalPolicy { settings[SettingKeys.harnessApprovalPolicy] }

  var rootChain: [HarnessFallbackCandidate] { config.globalFallbackPriority }

  func makeInitialDraft() -> HarnessDraftConfig {
    if let last = config.lastManualSelection() {
      return HarnessDraftConfig(
        kind: last.kind, model: last.model, selectionIsFixed: true, approvalPolicy: approvalPolicy)
    }
    if let selected = HarnessFallbackEvaluator.resolve(chain: rootChain, policy: policy).selected {
      return HarnessDraftConfig(
        kind: selected.kind, model: selected.model, approvalPolicy: approvalPolicy)
    }
    return HarnessDraftConfig(
      kind: HarnessAdapterResolver.resolveFirstAvailableKind(from: environment.adapterStatuses),
      approvalPolicy: approvalPolicy)
  }

  func resolveRootLaunch(for draft: HarnessDraftConfig, manualSelection: Bool = false)
    -> HarnessRootLaunchResolution
  {
    HarnessFallbackResolver.resolveRootLaunch(
      kind: draft.kind, model: draft.model, chain: rootChain, policy: policy,
      manualSelection: manualSelection)
  }

  func refreshFreshDraft(
    _ draft: inout HarnessDraftConfig,
    failure: HarnessConnectFailure?,
    availabilityChanged: Bool
  ) -> HarnessConnectFailure? {
    let initial = makeInitialDraft()
    let kindChanged =
      availabilityChanged
      ? draft.reselect(from: initial) : draft.fillUnresolvedKind(from: initial)
    draft.applyImplicitApprovalPolicy(approvalPolicy)
    return resolveFreshFailure(
      updatedDraft: draft, currentFailure: failure, kindChanged: kindChanged)
  }

  func resolveFreshFailure(
    updatedDraft: HarnessDraftConfig,
    currentFailure: HarnessConnectFailure?,
    kindChanged: Bool
  ) -> HarnessConnectFailure? {
    guard let currentFailure else { return nil }
    switch currentFailure {
    case .adapterNotInstalled, .adapterSetupRequired:
      guard let selectedKind = updatedDraft.kind else {
        return .from(HarnessAdapterResolver.representativeError(from: environment.adapterStatuses))
      }
      let kind = kindChanged ? selectedKind : currentFailure.focusKind ?? selectedKind
      guard let status = environment.adapterStatuses[kind], !status.isAvailable else {
        return nil
      }
      return status.resolutionError.map(HarnessConnectFailure.from) ?? currentFailure
    case .allFallbackCandidatesUnavailable:
      switch resolveRootLaunch(for: updatedDraft) {
      case .launch: return nil
      case .adapterError(let error): return .from(error)
      case .allCandidatesUnavailable(let resolution):
        return .allFallbackCandidatesUnavailable(resolution)
      }
    case .repositoryUntrusted:
      return currentFailure
    case .folderMissing, .other:
      return kindChanged ? nil : currentFailure
    }
  }
}
