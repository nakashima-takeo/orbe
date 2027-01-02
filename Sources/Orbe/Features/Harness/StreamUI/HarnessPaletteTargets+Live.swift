import Foundation

@MainActor
private func boundLiveHub(_ stream: HarnessStreamModel?, _ hub: HarnessHub?) -> HarnessHub? {
  guard let hub, !hub.closing, stream?.liveHub === hub else { return nil }
  return hub
}

extension HarnessModelCatalogSnapshot {
  var adapterStatuses: [HarnessAgentKind: HarnessAdapterStatus] {
    Dictionary(uniqueKeysWithValues: entries.map { ($0.kind, $0.adapterStatus) })
  }
}

extension HarnessModelPaletteTarget {
  static func live(
    stream: HarnessStreamModel,
    hub: HarnessHub,
    runtime: HarnessRuntime,
    settings: @escaping () -> EffectiveSettings,
    openAdapterSettings: @escaping (HarnessAgentKind) -> Void
  ) -> HarnessModelPaletteTarget {
    let workspaceId = hub.contextWorkspaceId
    let initialCatalog = runtime.modelCatalog(
      settings: settings(), workspaceId: workspaceId, currentHub: hub)
    let initialStatuses = initialCatalog.adapterStatuses
    return HarnessModelPaletteTarget(
      readState: { [weak stream, weak hub] in
        guard let hub = boundLiveHub(stream, hub), stream?.hasActiveInquiry != true else {
          return nil
        }
        let root = hub.sessionSnapshot(id: "s1")
        return HarnessModelTargetState(
          currentKind: root?.kind ?? hub.rootSession.kind,
          currentModel: root?.model ?? hub.modelChoice(forSession: "s1")?.currentValue,
          modelSwitchBlocker: hub.modelSwitchBlocker,
          parentHandoffBlocker: hub.parentHandoffBlocker
        )
      },
      initialCatalog: initialCatalog,
      refreshCatalog: { [weak stream, weak hub, weak runtime] in
        guard let runtime else { return initialCatalog }
        return runtime.modelCatalog(
          settings: settings(), workspaceId: workspaceId, currentHub: boundLiveHub(stream, hub),
          adapterStatuses: initialStatuses)
      },
      applySelection: .async { [weak stream, weak hub] selection in
        guard let hub = boundLiveHub(stream, hub) else {
          return .rejected(HarnessParentHandoffBlocker.closing.message)
        }
        return await applyLiveSelection(selection, hub: hub)
      },
      openAdapterSettings: openAdapterSettings,
      usageStore: runtime.usageStore,
      modelProbeStore: runtime.modelProbeStore,
      previewNow: nil,
      isDraft: false,
      confirmCurrent: .async { [weak stream, weak hub] in
        guard let hub = boundLiveHub(stream, hub) else {
          return .rejected(HarnessParentHandoffBlocker.closing.message)
        }
        return switch await hub.confirmCurrentModel() {
        case .changed: .kept
        case .rejected(let reason): .rejected(reason)
        }
      },
      efforts: stream.efforts,
      policy: stream.fallbackPolicy,
      connectedAgy: { [weak hub] in
        guard let hub, hub.rootSession.kind == .agy else { return nil }
        return hub.rootSession.connection?.adapterCommand
      }
    )
  }

  private static func applyLiveSelection(
    _ selection: HarnessModelTargetSelection,
    hub: HarnessHub
  ) async -> HarnessModelTargetResult {
    let rootKind = hub.rootSession.kind
    guard selection.kind == rootKind else {
      switch await hub.handoffRoot(to: selection.kind, model: selection.model, origin: .manual) {
      case .switched(let kind, let model): return .switched(kind: kind, model: model)
      case .rejected(let reason): return .rejected(reason)
      }
    }
    guard case .explicit(let requested) = selection.model else {
      return switch await hub.confirmCurrentModel() {
      case .changed: .switched(kind: rootKind, model: hub.sessionSnapshot(id: "s1")?.model)
      case .rejected(let reason): .rejected(reason)
      }
    }
    switch await hub.setModel(requested, origin: .manual) {
    case .switched(let model): return .switched(kind: rootKind, model: model)
    case .rejected(let reason): return .rejected(reason)
    }
  }
}

extension HarnessApprovalPolicyPaletteTarget {
  static func live(stream: HarnessStreamModel, hub: HarnessHub)
    -> HarnessApprovalPolicyPaletteTarget
  {
    HarnessApprovalPolicyPaletteTarget(
      readState: { [weak stream, weak hub] in
        guard let hub = boundLiveHub(stream, hub), stream?.hasActiveInquiry != true else {
          return nil
        }
        return HarnessApprovalPolicyTargetState(
          kind: hub.sessionSnapshot(id: "s1")?.kind ?? hub.rootSession.kind,
          currentPolicy: hub.approvalPolicy,
          blocker: hub.approvalPolicySwitchBlocker,
          hasRunningNextTurnApprovalSession: hub.hasRunningNextTurnApprovalSession
        )
      },
      applyPolicy: .async { [weak stream, weak hub] policy in
        guard let hub = boundLiveHub(stream, hub) else {
          return .rejected(HarnessParentHandoffBlocker.closing.message)
        }
        return await hub.setApprovalPolicy(policy)
      }
    )
  }
}

extension HarnessEffortPaletteTarget {
  static func live(
    stream: HarnessStreamModel, hub: HarnessHub, efforts: HarnessDefaultEffortSource
  ) -> HarnessEffortPaletteTarget {
    let liveEfforts = HarnessDefaultEffortSource(
      configStore: efforts.configStore,
      probeStore: efforts.probeStore,
      folder: efforts.folder,
      probeSource: { [weak hub] kind in
        guard let hub, !hub.closing, let conn = hub.rootSession.connection,
          hub.rootSession.kind == kind
        else { return nil }
        if let resolved = efforts.probeStore.probeSourceProvider(
          kind, conn.probeSource.customAdapterCommand, hub.contextWorkspaceId)
        {
          return resolved
        }
        let current = efforts.probeSource(kind)
        return HarnessProbeSource(
          kind: kind, workspaceId: hub.contextWorkspaceId,
          customAdapterCommand: conn.probeSource.customAdapterCommand,
          agyModels: conn.probeSource.agyModels,
          globalGeneration: current?.globalGeneration ?? conn.probeSource.globalGeneration,
          workspaceGeneration: current?.workspaceGeneration ?? conn.probeSource.workspaceGeneration,
          installationGeneration: current?.installationGeneration
            ?? conn.probeSource.installationGeneration)
      })
    return HarnessEffortPaletteTarget(
      readState: { [weak stream, weak hub] in
        guard let hub = boundLiveHub(stream, hub), stream?.hasActiveInquiry != true else {
          return nil
        }
        let root = hub.rootSession
        guard let model = root.currentModel, let effort = root.connection?.reportedConfig().effort
        else { return nil }
        return HarnessEffortTargetState(
          kind: root.kind,
          model: model,
          current: root.pendingEffort ?? effort.value,
          options: effort.selectableOptions(for: root.kind),
          recommended: root.connection.flatMap {
            efforts.probeStore.effortCatalog.connectedCandidates(for: $0.probeSource, model: model)?
              .recommended
          },
          blocker: hub.effortChangeBlocker,
          openingEffort: root.connection?.openingEffort,
          isConnectedAgy: root.kind == .agy
        )
      },
      applyEffort: .async { [weak stream, weak hub] value in
        guard let hub = boundLiveHub(stream, hub) else {
          return .rejected(HarnessEffortChangeBlocker.closing.message)
        }
        return await hub.setEffort(value)
      },
      efforts: liveEfforts
    )
  }
}
