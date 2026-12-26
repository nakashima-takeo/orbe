import Foundation

@MainActor
private func composableDraft(_ stream: HarnessStreamModel?) -> HarnessDraftPresentation? {
  guard let stream, !stream.isLive, stream.canCompose else { return nil }
  return stream.draftPresentation
}

extension HarnessModelPaletteTarget {
  static func draft(
    stream: HarnessStreamModel,
    runtime: HarnessRuntime,
    initialCatalog: HarnessModelCatalogSnapshot,
    settings: @escaping () -> EffectiveSettings,
    openAdapterSettings: @escaping (HarnessAgentKind) -> Void
  ) -> HarnessModelPaletteTarget {
    let initialStatuses = initialCatalog.adapterStatuses
    return HarnessModelPaletteTarget(
      readState: { [weak stream] in
        guard let draft = composableDraft(stream) else { return nil }
        return HarnessModelTargetState(
          currentKind: draft.kind,
          currentModel: draft.model,
          modelSwitchBlocker: nil,
          parentHandoffBlocker: nil
        )
      },
      initialCatalog: initialCatalog,
      refreshCatalog: { [weak stream, weak runtime] in
        guard let runtime else { return initialCatalog }
        return HarnessModelCatalog.rebuild(
          runtime: runtime,
          adapterStatuses: stream?.draftPresentation?.adapterStatuses ?? initialStatuses,
          currentHub: nil)
      },
      applySelection: .sync { [weak stream] selection in
        guard let stream, composableDraft(stream) != nil else {
          return .rejected(HarnessParentHandoffBlocker.closing.message)
        }
        let model: String? =
          switch selection.model {
          case .explicit(let id): id
          case .cliDefault: nil
          }
        stream.actions.onSetDraftModel(model, selection.kind)
        stream.usageStore?.refreshIfStale(kinds: [selection.kind])
        return .switched(kind: selection.kind, model: stream.draftPresentation?.model)
      },
      openAdapterSettings: openAdapterSettings,
      usageStore: runtime.usageStore,
      modelProbeStore: runtime.modelProbeStore,
      previewNow: nil,
      isDraft: true,
      efforts: stream.boundBody.map {
        HarnessDefaultEffortSource(runtime: runtime, folder: $0.cwd)
      },
      policy: stream.fallbackPolicy
    )
  }
}

extension HarnessApprovalPolicyPaletteTarget {
  static func draft(stream: HarnessStreamModel) -> HarnessApprovalPolicyPaletteTarget {
    HarnessApprovalPolicyPaletteTarget(
      readState: { [weak stream] in
        guard let draft = composableDraft(stream) else { return nil }
        return HarnessApprovalPolicyTargetState(
          kind: draft.kind,
          currentPolicy: draft.approvalPolicy,
          blocker: nil,
          hasRunningNextTurnApprovalSession: false
        )
      },
      applyPolicy: .sync { [weak stream] policy in
        guard let body = stream?.boundBody, composableDraft(stream) != nil else {
          return .rejected(HarnessParentHandoffBlocker.closing.message)
        }
        body.updateFreshDraft { $0.selectApprovalPolicy(policy) }
        return .switched(policy)
      }
    )
  }
}
