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
        source: hub.probeSourceProvider?(kind)?.inDirectory(hub.cwd))
    }
    hub.effortCandidatesProvider = { [weak self] kind, model in
      guard let source = self?.probeSourceProvider?(kind, workspaceId) else { return nil }
      return self?.effortCandidatesProvider?(source, model)
    }
    hub.agentModelOptionsProbe = { [weak self] kind, condition in
      await self?.agentModelOptionsProbe?(kind, condition, workspaceId)
    }
    hub.onManualModelSelection = { [weak self] kind, model in
      self?.onManualModelSelection?(kind, model)
    }
    hub.effortPolicyProvider = { [weak self, weak hub] kind, connected in
      guard let self else { return HarnessEffortPolicy() }
      let source =
        connected ?? self.probeSourceProvider?(kind, workspaceId)?.inDirectory(hub?.cwd)
      return self.effortPolicyProvider?(source, connected != nil) ?? HarnessEffortPolicy()
    }
    hub.onEffortObserved = { [weak self] observation in
      self?.onEffortObserved?(observation)
    }
    if let services = recoveryServicesProvider?(workspaceId) {
      hub.recoveryServices = services
    }
  }

  func makeModelCacheCallback(
    forward: HarnessModelChoiceObserver?
  ) -> HarnessModelChoiceObserver {
    { [weak self] source, choice in
      self?.recordSessionModelChoice(choice, from: source)
      forward?(source, choice)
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
