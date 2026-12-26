import Foundation

extension HarnessRuntime {
  func notifyFallbackSettingsChanged() {
    notifyFallbackPolicyChanged(.settings)
  }

  func notifyFallbackPolicyChanged(_ reason: HarnessFallbackPolicyChangeReason) {
    hubRegistry.clearVerifiedModelChoicesIfNeeded(for: reason)
    policySignals.bump()
    hubRegistry.broadcastFallbackPolicyChange(reason)
    onFallbackPolicyChanged?(reason)
  }

  func fallbackPolicyContext(
    settings: EffectiveSettings,
    adapterStatuses: [HarnessAgentKind: HarnessAdapterStatus],
    preferredHub: HarnessHub? = nil,
    catalog: HarnessModelCatalogSnapshot? = nil
  ) -> HarnessFallbackPolicyContext {
    let hints = hubRegistry.quotaModelHints(preferredHub: preferredHub)
      .overriding(with: catalog?.entry(for: .claude).options ?? [])
    return HarnessFallbackPolicyContext(
      threshold: settings.harnessFallbackThreshold,
      overagePolicy: settings.harnessFallbackOverage,
      reservedPools: configStore.reservedPools,
      quotasByKind: usageStore.quotasByKind,
      adapterStatuses: adapterStatuses,
      modelHints: hints,
      now: usageStore.now())
  }

  func recoveryServices(workspaceId: UUID) -> HarnessRecoveryServices {
    var services = HarnessRecoveryServices.standalone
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
      workspaceId: workspaceId,
      policy: fallbackPolicyContext(
        settings: settings, adapterStatuses: statuses, preferredHub: preferredHub))
  }
}
