import AppKit

/// ハーネス画面から `WindowController` へ通知・照会する操作クロージャ束の組み立て。
extension WindowController {
  func makeHarnessStreamActions(for tab: WorkspaceTab) -> HarnessStreamActions {
    var actions = HarnessStreamActions(
      onRetryConnect: { [weak self, weak tab] in
        guard let self, let tab else { return }
        MainActor.assumeIsolated { self.retryHarnessConnect(for: tab) }
      },
      onOpenAdapterSettings: { [weak self, weak tab] kind in
        guard let self, let tab else { return }
        self.openHarnessAdapterSettings(focusing: kind, sourceTab: tab)
      },
      onOpenModelPalette: { [weak self, weak tab] in
        guard let self, let tab else { return }
        self.showHarnessModelPalette(for: tab)
      },
      onOpenApprovalPolicyPalette: { [weak self, weak tab] in
        guard let self, let tab else { return }
        self.showHarnessApprovalPolicyPalette(for: tab)
      },
      onOpenSessionsPalette: { [weak self, weak tab] in
        guard let self, let tab else { return }
        self.showHarnessSessionsPalette(for: tab)
      },
      onOpenUsagePopover: { [weak self, weak tab] in
        guard let self, let tab else { return }
        self.showHarnessUsagePopover(for: tab)
      },
      loadInputHistory: { [weak self] cwd in
        guard let self else { return [] }
        return MainActor.assumeIsolated {
          (try? self.harnessConversationStore.loadInputHistory(cwd: cwd, limit: nil).map(\.text))
            ?? []
        }
      },
      loadTrustedSkills: { [weak self, weak tab] cwd in
        guard let self else { return [] }
        let snapshot = self.harnessConfigStore.snapshot()
        let workspaceId = tab.flatMap { t in
          self.store.workspaceIndex(of: t).map { self.workspaces[$0].id }
        }
        return await Task.detached(priority: .userInitiated) {
          HarnessExtensionCatalogLoader.loadRuntime(
            repositoryPath: cwd,
            policyForTarget: {
              snapshot.extensionCatalogPolicy(target: $0, workspaceId: workspaceId)
            }
          ).runtime.skills
        }.value
      },
      onStreamStateChanged: { [weak self, weak tab] in
        guard let self, let tab else { return }
        self.syncOpenHarnessPalettes(for: tab)
      }
    )
    bindFreshDraftActions(to: &actions, for: tab)
    return actions
  }

  /// 0 ターン目（ドラフト・初回接続中・初回失敗）の操作。
  private func bindFreshDraftActions(to actions: inout HarnessStreamActions, for tab: WorkspaceTab)
  {
    actions.onSubmitFreshFirstInput = { [weak self, weak tab] raw in
      guard let self, let tab else { return false }
      return MainActor.assumeIsolated { self.submitFreshFirstInput(raw, for: tab) }
    }
    actions.onCancelFreshConnect = { [weak self, weak tab] in
      guard let self, let tab else { return }
      MainActor.assumeIsolated { self.cancelFreshHarnessConnect(for: tab) }
    }
    actions.onSelectDraftCLI = { [weak self, weak tab] kind in
      MainActor.assumeIsolated { self?.selectDraftCLI(kind, for: tab) }
    }
    actions.onSetDraftModel = { [weak self, weak tab] model, kind in
      MainActor.assumeIsolated { self?.selectDraftModel(kind: kind, model: model, for: tab) }
    }
    actions.onReturnToDraft = { [weak tab] in
      MainActor.assumeIsolated { tab?.harnessBody?.clearFreshConnectFailure() }
    }
  }

  /// ドラフトの 3 CLI 溝切替。別の CLI へ移るときはその CLI で直近に手動選択したモデルを復元し、直近の CLI として記録する。
  @MainActor
  func selectDraftCLI(_ kind: HarnessAgentKind, for tab: WorkspaceTab?) {
    guard let body = tab?.harnessBody, let draft = body.draftConfig, draft.kind != kind else {
      return
    }
    let restored = harnessConfigStore.snapshot().lastManualModel(for: kind)
    body.updateFreshDraft({ $0.select(kind: kind, model: restored) }, clearFailure: true)
    try? harnessConfigStore.recordManualAgentSelection(kind: kind)
  }

  /// ドラフトのモデルの手動選択（`⌘M`・`/model <id>`）。直近の手動選択として記録する。
  @MainActor
  func selectDraftModel(kind: HarnessAgentKind, model: String?, for tab: WorkspaceTab?) {
    guard let body = tab?.harnessBody, body.draftConfig != nil else { return }
    body.updateFreshDraft({ $0.select(kind: kind, model: model) }, clearFailure: true)
    try? harnessConfigStore.recordManualSelection(kind: kind, model: body.draftConfig?.model)
  }
}
