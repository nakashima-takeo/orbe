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
      if let index = changes.firstIndex(where: {
        if case .adapterConfiguration = $0.reason {
          return $0.targetHubIds == targetHubIds
        }
        return false
      }), case .adapterConfiguration(let previous) = changes[index].reason {
        changes[index] = PolicyChange(
          reason: .adapterConfiguration(previous.union(kinds)), targetHubIds: targetHubIds)
      } else {
        let insertAt =
          changes.firstIndex(where: {
            if case .adapterConfiguration = $0.reason { return false }
            return true
          }) ?? changes.endIndex
        changes.insert(change, at: insertAt)
      }
    case .usage(let kind, let isManual):
      let sameTargets = changes.indices.filter { changes[$0].targetHubIds == targetHubIds }
      if let index = sameTargets.first(where: { changes[$0].reason == .usage(kind) }) {
        if isManual { changes[index] = change }
      } else if !sameTargets.contains(where: { changes[$0].reason == .usage(kind, isManual: true) })
      {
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
    guard !changes.isEmpty else { return }
    for change in changes {
      hubRegistry.clearVerifiedModelChoicesIfNeeded(
        for: change.reason, targetHubIds: change.targetHubIds)
    }
    policySignals.bump()
    for change in changes {
      hubRegistry.broadcastFallbackPolicyChange(change.reason, targetHubIds: change.targetHubIds)
      onFallbackPolicyChanged?(change.reason)
    }
  }

  func fallbackPolicyContext(
    settings: EffectiveSettings,
    adapterStatuses: [HarnessAgentKind: HarnessAdapterStatus],
    preferredHub: HarnessHub? = nil, workspaceId: UUID? = nil, cwd: String? = nil,
    modelHints: HarnessQuotaModelHints? = nil
  ) -> HarnessFallbackPolicyContext {
    HarnessFallbackPolicyContext(
      threshold: settings.harnessFallbackThreshold,
      overagePolicy: settings.harnessFallbackOverage,
      reservedPools: configStore.reservedPools,
      quotasByKind: usageStore.launchQuotas(
        agyCommand: settings[SettingKeys.harnessAdapterCommand(for: .agy)],
        cwd: preferredHub?.cwd ?? cwd),
      adapterStatuses: adapterStatuses,
      modelHints: modelHints
        ?? hubRegistry.launchModelHints(
          for: probeSource(
            for: .claude, workspaceId: workspaceId,
            customAdapterCommand: settings[SettingKeys.harnessAdapterCommandClaude]),
          hub: preferredHub),
      now: usageStore.now())
  }

  func recoveryServices(workspaceId: UUID) -> HarnessRecoveryServices {
    var services = HarnessRecoveryServices.standalone
    services.performBatchedPolicyUpdates = { [weak self] body in
      guard let self else { return body() }
      self.performBatchedFallbackPolicyChanges(body)
    }
    services.connectedAgyQuota = { [weak usageStore] in
      usageStore?.agyQuota(for: $0, verified: $1, model: $2)
    }
    services.agyQueryProgress = { [weak usageStore] adapter, model in
      guard let usageStore else { return (0, 0) }
      return (usageStore.nextSerial, usageStore.verifiedRecovery(for: adapter, model: model))
    }
    services.agyAdapterCommand = { [weak self] in
      guard let self else { return nil }
      return try? self.adapterResolver.resolveCommand(
        for: .agy, settings: self.effectiveSettingsForWorkspace(workspaceId))
    }
    services.refreshUsage = { [weak self] kinds in
      guard let self else { return }
      let settings = self.effectiveSettingsForWorkspace(workspaceId)
      let commands = Dictionary(
        uniqueKeysWithValues: kinds.map {
          ($0, settings[SettingKeys.harnessAdapterCommand(for: $0)])
        })
      await self.usageStore.refresh(
        kinds: kinds, customAdapterCommands: commands, workspaceId: workspaceId
      ).value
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
        settings: settings, adapterStatuses: statuses, preferredHub: preferredHub,
        workspaceId: workspaceId))
  }
}
