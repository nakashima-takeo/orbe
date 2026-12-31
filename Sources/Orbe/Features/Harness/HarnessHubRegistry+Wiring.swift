import Foundation

extension HarnessHubRegistry {
  func wireRuntimeServices(hub: HarnessHub) {
    let workspaceId = hub.contextWorkspaceId
    hub.hookRunner = hookRunner
    hub.inquiryQueue.onChange = { [weak self] in self?.onInquiryChange?($0) }
    hub.nextModelChoiceObservationSeq = { [weak self] in
      self?.nextModelChoiceObservationSeq() ?? 0
    }
    hub.onQuotaModelHintsSourceChanged = { [weak self] in
      self?.emitQuotaModelHintsChangeIfNeeded()
    }
    hub.agyQuotaVerifier = { [weak self] model, usage in
      await self?.agyQuotaVerifier?(model, usage, workspaceId) ?? .inconclusive
    }
    hub.listModelsProvider = { [weak self, weak hub] input in
      guard let self, let hub, let provider = self.listModelsProvider else {
        throw HarnessHubError.toolRejected(
          message: HarnessMessages.listModelsUnavailableError, reason: nil)
      }
      return try await provider(input, workspaceId, hub)
    }
    hub.fallbackLaunchContextProvider = { [weak self, weak hub] in
      self?.fallbackLaunchContextProvider?(workspaceId, hub)
    }
    hub.probeSourceProvider = { [weak self] kind in
      self?.probeSourceProvider?(kind, workspaceId)
    }
    hub.agentModelOptionsProvider = { [weak self, weak hub] kind, caller in
      guard let hub else { return .empty }
      return HarnessModelCatalog.resolveAgentOptions(
        for: kind, caller: caller, hub: hub, hubRegistry: self,
        source: hub.probeSourceProvider?(kind))
    }
    hub.effortCandidatesProvider = { [weak self] kind, model in
      self?.effortCandidatesProvider?(kind, model)
    }
    hub.agentModelOptionsProbe = { [weak self] kind, condition in
      await self?.agentModelOptionsProbe?(kind, condition, workspaceId)
    }
    hub.onManualModelSelection = { [weak self] kind, model in
      self?.onManualModelSelection?(kind, model)
    }
    hub.effortPolicyProvider = { [weak self] in
      self?.effortPolicyProvider?() ?? HarnessEffortPolicy()
    }
    hub.onEffortObserved = { [weak self] observation in
      self?.onEffortObserved?(observation)
    }
    if let services = recoveryServicesProvider?(workspaceId) {
      hub.recoveryServices = services
    }
  }

  func makeModelCacheCallback(
    forward: ((HarnessAgentKind, HarnessModelChoice) -> Void)?
  ) -> (HarnessAgentKind, HarnessModelChoice) -> Void {
    { [weak self] kind, choice in
      self?.recordSessionModelChoice(choice, for: kind)
      forward?(kind, choice)
    }
  }

  func makeUsageSignalCallback(
    forward: ((HarnessUsageSignal) -> Void)?
  ) -> (HarnessUsageSignal) -> Void {
    { [weak self] signal in
      self?.onUsageSignal?(signal)
      forward?(signal)
    }
  }
}
