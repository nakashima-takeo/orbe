import Foundation

/// ハーネス画面が開封時と同じハブへライブ接続している間だけ、そのハブを返す（非ライブ化・差し替え・閉鎖で `nil`）。
@MainActor
private func boundLiveHub(_ stream: HarnessStreamModel?, _ hub: HarnessHub?) -> HarnessHub? {
  guard let hub, !hub.closing, stream?.liveHub === hub else { return nil }
  return hub
}

extension HarnessModelCatalog {
  /// 3 CLI の候補を解決し直し、渡したアダプタ診断と最新の設定でカタログを組み直す（I/O なし）。
  @MainActor
  static func rebuild(
    runtime: HarnessRuntime,
    settings: EffectiveSettings,
    adapterStatuses: [HarnessAgentKind: HarnessAdapterStatus],
    currentHub: HarnessHub?
  ) -> HarnessModelCatalogSnapshot {
    var resolved: [HarnessAgentKind: HarnessModelCatalogResolvedOptions] = [:]
    for kind in HarnessAgentKind.allCases {
      resolved[kind] = resolveOptions(
        for: kind, hubRegistry: runtime.hubRegistry, currentHub: currentHub)
    }
    return build(
      settings: settings, adapterStatuses: adapterStatuses, resolvedOptions: resolved,
      currentRootKind: currentHub?.rootSession.kind)
  }
}

extension HarnessModelCatalogSnapshot {
  /// カタログに含まれるアダプタ診断。
  var adapterStatuses: [HarnessAgentKind: HarnessAdapterStatus] {
    Dictionary(uniqueKeysWithValues: entries.map { ($0.kind, $0.adapterStatus) })
  }
}

extension HarnessModelPaletteTarget {
  /// ハーネス画面の稼働中ハブへ接続する。同一 CLI はモデル切替、別 CLI は親ハンドオフへ委譲する。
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
        guard let hub = boundLiveHub(stream, hub) else { return nil }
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
        return HarnessModelCatalog.rebuild(
          runtime: runtime, settings: settings(), adapterStatuses: initialStatuses,
          currentHub: boundLiveHub(stream, hub))
      },
      applySelection: .async { [weak stream, weak hub] selection in
        guard let hub = boundLiveHub(stream, hub) else {
          return .rejected(HarnessParentHandoffBlocker.closing.message)
        }
        return await applyLiveSelection(selection, hub: hub)
      },
      openAdapterSettings: openAdapterSettings,
      fetchModels: { [weak runtime] kind, force in
        _ = await runtime?.modelProbeStore.fetchModels(for: kind, force: force)
      },
      usageStore: runtime.usageStore,
      modelProbeStore: runtime.modelProbeStore,
      previewNow: nil,
      isDraft: false
    )
  }

  private static func applyLiveSelection(
    _ selection: HarnessModelTargetSelection,
    hub: HarnessHub
  ) async -> HarnessModelTargetResult {
    let rootKind = hub.rootSession.kind
    guard selection.kind == rootKind else {
      switch await hub.handoffRoot(to: selection.kind, model: selection.model) {
      case .switched(let kind, let model): return .switched(kind: kind, model: model)
      case .rejected(let reason): return .rejected(reason)
      }
    }
    let requested: String?
    switch selection.model {
    case .explicit(let id): requested = id
    case .defaultModel(let id): requested = id
    }
    guard let requested else {
      return .switched(kind: rootKind, model: hub.sessionSnapshot(id: "s1")?.model)
    }
    switch await hub.setModel(requested) {
    case .switched(let model): return .switched(kind: rootKind, model: model)
    case .rejected(let reason): return .rejected(reason)
    }
  }
}

extension HarnessApprovalPolicyPaletteTarget {
  /// ハーネス画面の稼働中ハブの承認ポリシーへ接続する。
  static func live(stream: HarnessStreamModel, hub: HarnessHub)
    -> HarnessApprovalPolicyPaletteTarget
  {
    HarnessApprovalPolicyPaletteTarget(
      readState: { [weak stream, weak hub] in
        guard let hub = boundLiveHub(stream, hub) else { return nil }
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
