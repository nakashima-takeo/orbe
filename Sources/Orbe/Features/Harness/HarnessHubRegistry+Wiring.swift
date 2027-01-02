import Foundation

extension HarnessHubRegistry {
  func wireRuntimeServices(
    hub: HarnessHub, forwardUsageSignal: ((HarnessUsageSignal) -> Void)? = nil
  ) {
    let workspaceId = hub.contextWorkspaceId
    hub.hookRunner = hookRunner
    hub.usageSignalWithOutcome = { [weak self] signal in
      self?.dispatchUsageSignal(signal, forward: forwardUsageSignal)
    }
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
    let hubCwd = hub.cwd
    hub.installationGenerationProvider = { [weak self] kind in
      self?.adapterConfiguration?.installationGeneration(for: kind) ?? 0
    }
    hub.probeSourceProvider = { [weak self] kind in
      self?.probeSourceProvider?(kind, workspaceId, hubCwd)
    }
    hub.agentModelOptionsProvider = { [weak self, weak hub] kind, caller in
      guard let hub else { return .empty }
      return HarnessModelCatalog.resolveAgentOptions(
        for: kind, caller: caller, hub: hub, hubRegistry: self,
        source: hub.probeSourceProvider?(kind))
    }
    wireModelAndEffortServices(hub: hub, workspaceId: workspaceId, hubCwd: hubCwd)
    if let services = recoveryServicesProvider?(workspaceId) {
      hub.recoveryServices = services
    }
  }

  private func wireModelAndEffortServices(
    hub: HarnessHub, workspaceId: UUID, hubCwd: String
  ) {
    hub.effortCandidatesProvider = { [weak self] kind, model in
      guard let source = self?.probeSourceProvider?(kind, workspaceId, hubCwd) else { return nil }
      return self?.effortCandidatesProvider?(source, model)
    }
    hub.agentModelOptionsProbe = { [weak self] kind, condition in
      await self?.agentModelOptionsProbe?(kind, condition, workspaceId, hubCwd)
    }
    hub.onManualModelSelection = { [weak self] kind, model in
      self?.onManualModelSelection?(kind, model)
    }
    hub.effortPolicyProvider = { [weak self] kind, connected in
      guard let self else { return HarnessEffortPolicy() }
      let source = connected ?? self.probeSourceProvider?(kind, workspaceId, hubCwd)
      return self.effortPolicyProvider?(source, connected != nil) ?? HarnessEffortPolicy()
    }
    hub.onEffortObserved = { [weak self] observation in
      self?.onEffortObserved?(observation)
    }
    hub.onSessionModelChoiceRecorded = { [weak self] source, choice, validity in
      self?.recordSessionModelChoice(choice, from: source, validity: validity)
    }
    hub.onConnectionChanged = { [weak self] in
      self?.onConnectionsChanged?()
    }
  }

  func setUsageSignalHandler(
    _ handler:
      @escaping @MainActor (HarnessUsageSignal) -> HarnessUsageStore.RuntimeQuotaRecordOutcome?
  ) {
    onUsageSignal = { _ = handler($0) }
    usageSignalWithOutcome = handler
  }

  func dispatchUsageSignal(
    _ signal: HarnessUsageSignal,
    forward: ((HarnessUsageSignal) -> Void)? = nil
  ) -> HarnessUsageStore.RuntimeQuotaRecordOutcome? {
    let outcome: HarnessUsageStore.RuntimeQuotaRecordOutcome?
    if let handler = usageSignalWithOutcome {
      outcome = handler(signal)
    } else {
      onUsageSignal?(signal)
      outcome = nil
    }
    forward?(signal)
    return outcome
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
