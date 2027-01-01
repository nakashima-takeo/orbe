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
    workspaceId: UUID,
    settings: @escaping () -> EffectiveSettings,
    openAdapterSettings: @escaping (HarnessAgentKind) -> Void
  ) -> HarnessModelPaletteTarget? {
    guard let body = stream.boundBody else { return nil }
    let latestSettings = settings()
    let initialCatalog = runtime.modelCatalog(
      settings: latestSettings, workspaceId: workspaceId, cwd: stream.resolvedCwdPath())
    let inspection = HarnessWorkspaceInspection.make(
      settings: latestSettings, runtime: runtime,
      adapterStatuses: initialCatalog.adapterStatuses, workspaceId: workspaceId,
      cwd: stream.resolvedCwdPath())
    body.updateDraftEnvironment(inspection.environment) { draft, failure in
      if failure == nil { draft.fillUnresolvedKind(from: inspection.makeInitialDraft()) }
      return failure
    }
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
        return runtime.modelCatalog(
          settings: settings(), workspaceId: workspaceId, cwd: stream?.resolvedCwdPath(),
          adapterStatuses: stream?.draftPresentation?.adapterStatuses ?? initialStatuses)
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
        HarnessUsageSelection(efforts: stream.efforts).refresh(
          in: stream.usageStore, kinds: [selection.kind], manual: false)
        return .switched(kind: selection.kind, model: stream.draftPresentation?.model)
      },
      openAdapterSettings: openAdapterSettings,
      usageStore: runtime.usageStore,
      modelProbeStore: runtime.modelProbeStore,
      previewNow: nil,
      isDraft: true,
      confirmCurrent: .sync { [weak stream] in
        guard let stream, let draft = composableDraft(stream), let kind = draft.kind else {
          return .rejected(HarnessParentHandoffBlocker.closing.message)
        }
        stream.actions.onSetDraftModel(draft.model, kind)
        return .kept
      },
      efforts: stream.efforts,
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

extension HarnessEffortPaletteTarget {
  static func draft(stream: HarnessStreamModel, efforts: HarnessDefaultEffortSource)
    -> HarnessEffortPaletteTarget
  {
    HarnessEffortPaletteTarget(
      readState: { [weak stream] in
        guard let draft = composableDraft(stream), let kind = draft.kind, let model = draft.model,
          let effort = draft.effort(from: efforts)
        else { return nil }
        let candidates = efforts.candidates(for: kind, model: model)
        let current: String? = if case .value(let value) = effort { value } else { nil }
        return HarnessEffortTargetState(
          kind: kind,
          model: model,
          current: current,
          options: candidates?.options,
          recommended: candidates?.recommended,
          draftSource: efforts.target(for: kind),
          blocker: nil
        )
      },
      applyEffort: .sync { [weak stream] value in
        guard let body = stream?.boundBody, let draft = composableDraft(stream),
          let kind = draft.kind, let model = draft.model
        else { return .rejected(HarnessEffortChangeBlocker.closing.message) }
        body.updateFreshDraft {
          $0.selectEffort(HarnessEffortChoice(kind: kind, model: model, effort: value))
        }
        return .changed
      },
      efforts: efforts
    )
  }
}
