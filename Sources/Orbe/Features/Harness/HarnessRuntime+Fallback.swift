import Foundation

extension HarnessRuntime {
  func notifyFallbackSettingsChanged() {
    notifyFallbackPolicyChanged(.settings)
  }

  func performBatchedFallbackPolicyChanges(_ body: @MainActor () -> Void) {
    guard batchedPolicyChanges == nil else { return body() }
    batchedPolicyChanges = []
    body()
    let changes = batchedPolicyChanges ?? []
    batchedPolicyChanges = nil
    deliverFallbackPolicyChanges(changes)
  }

  func notifyFallbackPolicyChanged(_ reason: HarnessFallbackPolicyChangeReason) {
    guard var changes = batchedPolicyChanges else {
      deliverFallbackPolicyChanges([reason])
      return
    }
    guard !changes.contains(reason) else { return }
    switch reason {
    case .adapterConfiguration(let kinds):
      if case .adapterConfiguration(let previous) = changes.first {
        changes[0] = .adapterConfiguration(previous.union(kinds))
      } else {
        changes.insert(reason, at: 0)
      }
    case .usage(let kind):
      let index = changes.firstIndex(of: .modelOptions(kind)) ?? changes.endIndex
      changes.insert(reason, at: index)
    default:
      changes.append(reason)
    }
    batchedPolicyChanges = changes
  }

  private func deliverFallbackPolicyChanges(_ changes: [HarnessFallbackPolicyChangeReason]) {
    guard let first = changes.first else { return }
    hubRegistry.clearVerifiedModelChoicesIfNeeded(for: first)
    policySignals.bump()
    for reason in changes {
      hubRegistry.broadcastFallbackPolicyChange(reason)
      onFallbackPolicyChanged?(reason)
    }
  }

  func fallbackPolicyContext(
    settings: EffectiveSettings,
    adapterStatuses: [HarnessAgentKind: HarnessAdapterStatus],
    preferredHub: HarnessHub? = nil
  ) -> HarnessFallbackPolicyContext {
    HarnessFallbackPolicyContext(
      threshold: settings.harnessFallbackThreshold,
      overagePolicy: settings.harnessFallbackOverage,
      reservedPools: configStore.reservedPools,
      quotasByKind: usageStore.quotasByKind,
      adapterStatuses: adapterStatuses,
      modelHints: hubRegistry.quotaModelHints(preferredHub: preferredHub),
      now: usageStore.now())
  }

  func recoveryServices(workspaceId: UUID) -> HarnessRecoveryServices {
    var services = HarnessRecoveryServices.standalone
    services.performBatchedPolicyUpdates = { [weak self] body in
      guard let self else { return body() }
      self.performBatchedFallbackPolicyChanges(body)
    }
    services.refreshUsage = { [weak self] kinds in
      guard let self else { return [] }
      let settings = self.effectiveSettingsForWorkspace(workspaceId)
      let commands = Dictionary(
        uniqueKeysWithValues: kinds.map {
          ($0, settings[SettingKeys.harnessAdapterCommand(for: $0)])
        })
      return await self.usageStore.refreshForRecovery(kinds: kinds, customAdapterCommands: commands)
    }
    services.hasLiveQuotaConnection = { [weak usageStore] kind in
      guard let usageStore else { return false }
      return usageStore.liveQuotaConnection(kind) != nil
        && usageStore.quota(for: kind).state == .loaded
    }
    return services
  }

  func fallbackLaunchContext(
    workspaceId: UUID,
    preferredHub: HarnessHub? = nil
  ) -> HarnessFallbackLaunchContext {
    let settings = effectiveSettingsForWorkspace(workspaceId)
    let statuses = inspectAdapters(settings: settings)
    return HarnessFallbackLaunchContext(
      config: configStore.snapshot(),
      policy: fallbackPolicyContext(
        settings: settings, adapterStatuses: statuses, preferredHub: preferredHub))
  }
}
