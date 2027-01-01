import Foundation

@MainActor
private func boundLiveHub(_ stream: HarnessStreamModel?, _ hub: HarnessHub?) -> HarnessHub? {
  guard let hub, !hub.closing, stream?.liveHub === hub else { return nil }
  return hub
}

extension HarnessModelCatalog {
  @MainActor
  static func rebuild(
    runtime: HarnessRuntime,
    adapterStatuses: [HarnessAgentKind: HarnessAdapterStatus],
    currentHub: HarnessHub?
  ) -> HarnessModelCatalogSnapshot {
    var resolved: [HarnessAgentKind: HarnessModelCatalogResolvedOptions] = [:]
    for kind in HarnessAgentKind.allCases {
      resolved[kind] = resolveOptions(
        for: kind, hubRegistry: runtime.hubRegistry, currentHub: currentHub)
    }
    return build(
      adapterStatuses: adapterStatuses, resolvedOptions: resolved,
      currentRootKind: currentHub?.rootSession.kind)
  }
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
    let initialCatalog = runtime.modelCatalog(settings: settings(), currentHub: hub)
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
          nextTurnSelection: hub.nextTurnModel?.selection,
          modelSwitchBlocker: hub.modelSwitchBlocker,
          cliSelectionBlocker: hub.cliSelectionBlocker
        )
      },
      initialCatalog: initialCatalog,
      refreshCatalog: { [weak stream, weak hub, weak runtime] in
        guard let runtime else { return initialCatalog }
        return HarnessModelCatalog.rebuild(
          runtime: runtime, adapterStatuses: initialStatuses,
          currentHub: boundLiveHub(stream, hub))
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
        return await confirmLiveSelection(hub: hub)
      },
      efforts: stream.efforts,
      policy: stream.fallbackPolicy
    )
  }

  private static func confirmLiveSelection(hub: HarnessHub) async -> HarnessModelTargetResult {
    if let next = hub.nextTurnModel { return await applyLiveSelection(next.selection, hub: hub) }
    guard !hub.isRootTurnActive else { return .kept }
    return switch await hub.restoreDefaultEffort() {
    case .changed: .kept
    case .rejected(let reason): .rejected(reason)
    }
  }

  private static func applyLiveSelection(
    _ selection: HarnessModelTargetSelection,
    hub: HarnessHub
  ) async -> HarnessModelTargetResult {
    let rootKind = hub.rootSession.kind
    guard selection.kind == rootKind else {
      switch await hub.handoffRoot(to: selection.kind, model: selection.model, origin: .manual) {
      case .switched(let kind, let model): return .switched(kind: kind, model: model)
      case .appliesNextTurn: return .appliesNextTurn
      case .rejected(let reason): return .rejected(reason)
      }
    }
    guard case .explicit(let requested) = selection.model else {
      return .switched(kind: rootKind, model: hub.sessionSnapshot(id: "s1")?.model)
    }
    switch await hub.setModel(requested, origin: .manual) {
    case .switched(let model): return .switched(kind: rootKind, model: model)
    case .appliesNextTurn: return .appliesNextTurn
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
    HarnessEffortPaletteTarget(
      readState: { [weak stream, weak hub] in
        guard let hub = boundLiveHub(stream, hub), stream?.hasActiveInquiry != true else {
          return nil
        }
        if let next = hub.nextTurnModel {
          guard let model = next.selection.modelId, let effort = next.effort(from: efforts) else {
            return nil
          }
          return HarnessEffortTargetState(
            kind: next.selection.kind, model: model, effort: effort, from: efforts,
            blocker: hub.effortChangeBlocker)
        }
        let root = hub.rootSession
        guard let model = root.currentModel, let effort = root.connection?.reportedConfig().effort
        else { return nil }
        return HarnessEffortTargetState(
          kind: root.kind,
          model: model,
          current: root.pendingEffort ?? effort.value,
          options: effort.selectableOptions(for: root.kind),
          recommended: efforts.catalog.candidates(for: root.kind, model: model)?.recommended,
          blocker: hub.effortChangeBlocker
        )
      },
      applyEffort: .async { [weak stream, weak hub] value in
        guard let hub = boundLiveHub(stream, hub) else {
          return .rejected(HarnessEffortChangeBlocker.closing.message)
        }
        return await hub.setEffort(value)
      },
      efforts: efforts
    )
  }
}
