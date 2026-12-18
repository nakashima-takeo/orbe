import Foundation

/// 0 ターン目（ドラフト・初回失敗）で入力できる間だけ、そのドラフトの表示用写像を返す
/// （接続中・接続完了・閉鎖で `nil` になり、開いているポップオーバーを閉じる）。
@MainActor
private func composableDraft(_ stream: HarnessStreamModel?) -> HarnessDraftPresentation? {
  guard let stream, !stream.isLive, stream.canCompose else { return nil }
  return stream.draftPresentation
}

extension HarnessModelPaletteTarget {
  /// 0 ターン目のドラフト構成へ接続する。選択は外部プロセスを起動せず、同じターンでドラフトへ反映する。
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
          currentModel: draft.effectiveModel,
          currentModelIsExplicit: draft.modelIsExplicit,
          modelSwitchBlocker: nil,
          parentHandoffBlocker: nil
        )
      },
      initialCatalog: initialCatalog,
      refreshCatalog: { [weak stream, weak runtime] in
        guard let runtime else { return initialCatalog }
        return HarnessModelCatalog.rebuild(
          runtime: runtime, settings: settings(),
          adapterStatuses: stream?.draftPresentation?.adapterStatuses ?? initialStatuses,
          currentHub: nil)
      },
      applySelection: .sync { [weak stream] selection in
        guard let body = stream?.boundBody, composableDraft(stream) != nil else {
          return .rejected(HarnessParentHandoffBlocker.closing.message)
        }
        body.updateFreshDraft(
          { draft in
            switch selection.model {
            case .explicit(let id): draft.selectExplicitModel(id, for: selection.kind)
            case .defaultModel: draft.selectDefaultModel(for: selection.kind)
            }
          }, clearFailure: true)
        return .switched(kind: selection.kind, model: stream?.draftPresentation?.effectiveModel)
      },
      openAdapterSettings: openAdapterSettings,
      fetchModels: { [weak runtime] kind, force in
        _ = await runtime?.modelProbeStore.fetchModels(for: kind, force: force)
      },
      usageStore: runtime.usageStore,
      modelProbeStore: runtime.modelProbeStore,
      previewNow: nil,
      isDraft: true
    )
  }
}

extension HarnessApprovalPolicyPaletteTarget {
  /// 0 ターン目のドラフト構成の承認ポリシーへ接続する（接続後の最初のセッションへ適用する）。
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
