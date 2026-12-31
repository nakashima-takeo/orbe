import Foundation

extension HarnessHubRegistry {
  func wireRuntimeServices(hub: HarnessHub, workspaceId: UUID) {
    hub.hookRunner = hookRunner
    hub.inquiryQueue.onChange = { [weak self] in self?.onInquiryChange?($0) }
    hub.nextModelChoiceObservationSeq = { [weak self] in
      self?.nextModelChoiceObservationSeq() ?? 0
    }
    hub.onQuotaModelHintsSourceChanged = { [weak self] in
      self?.emitQuotaModelHintsChangeIfNeeded()
    }
    hub.agyQuotaVerifier = { [weak self] model in
      await self?.agyQuotaVerifier?(model) ?? .inconclusive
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
    hub.agentModelOptionsProvider = { [weak self, weak hub] kind, caller in
      guard let hub else { return [] }
      return HarnessModelCatalog.resolveAgentOptions(
        for: kind, caller: caller, hub: hub, hubRegistry: self)
    }
    hub.effortCandidatesProvider = { [weak self] kind, model in
      self?.effortCandidatesProvider?(kind, model)
    }
    hub.agentModelOptionsProbe = { [weak self] kind, condition in
      guard let probe = self?.agentModelOptionsProbe else {
        return .failed(HarnessMessages.listModelsUnavailableError)
      }
      return await probe(kind, condition, workspaceId)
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
