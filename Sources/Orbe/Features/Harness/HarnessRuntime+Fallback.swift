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

  struct PolicyChange {
    let reason: HarnessFallbackPolicyChangeReason
    var targetHubIds: Set<ObjectIdentifier>?
  }

  func notifyFallbackPolicyChanged(
    _ reason: HarnessFallbackPolicyChangeReason, targetHubIds: Set<ObjectIdentifier>? = nil
  ) {
    let change = PolicyChange(reason: reason, targetHubIds: targetHubIds)
    guard var changes = batchedPolicyChanges else {
      deliverFallbackPolicyChanges([change])
      return
    }
    switch reason {
    case .adapterConfiguration(let kinds):
      if case .adapterConfiguration(let previous) = changes.first?.reason {
        changes[0] = PolicyChange(reason: .adapterConfiguration(previous.union(kinds)))
      } else {
        changes.insert(change, at: 0)
      }
    case .usage(let kind, let isManual):
      if let index = changes.firstIndex(where: { $0.reason == .usage(kind) }) {
        if isManual { changes[index] = change }
      } else if !changes.contains(where: { $0.reason == .usage(kind, isManual: true) }) {
        let index = changes.firstIndex { $0.reason == .modelOptions(kind) } ?? changes.endIndex
        changes.insert(change, at: index)
      }
    case .modelOptions:
      if let index = changes.firstIndex(where: { $0.reason == reason }) {
        if let previous = changes[index].targetHubIds, let targetHubIds {
          changes[index].targetHubIds = previous.union(targetHubIds)
        } else {
          changes[index].targetHubIds = nil
        }
      } else {
        changes.append(change)
      }
    default:
      if !changes.contains(where: { $0.reason == reason }) { changes.append(change) }
    }
    batchedPolicyChanges = changes
  }

  private func deliverFallbackPolicyChanges(_ changes: [PolicyChange]) {
    guard let first = changes.first else { return }
    hubRegistry.clearVerifiedModelChoicesIfNeeded(for: first.reason)
    policySignals.bump()
    for change in changes {
      hubRegistry.broadcastFallbackPolicyChange(change.reason, targetHubIds: change.targetHubIds)
      onFallbackPolicyChanged?(change.reason)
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
