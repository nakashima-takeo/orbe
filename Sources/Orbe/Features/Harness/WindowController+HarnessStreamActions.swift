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
          HarnessCatalogLoader.loadRuntime(
            repositoryPath: cwd,
            workspaceId: workspaceId,
            config: snapshot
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
    actions.onSelectDraftCLI = { [weak tab] kind in
      MainActor.assumeIsolated {
        tab?.harnessBody?.updateFreshDraft({ $0.selectCLI(kind) }, clearFailure: true)
      }
    }
    actions.onSetDraftExplicitModel = { [weak tab] model, kind in
      MainActor.assumeIsolated {
        tab?.harnessBody?.updateFreshDraft(
          { $0.selectExplicitModel(model, for: kind) }, clearFailure: true)
      }
    }
    actions.onReturnToDraft = { [weak tab] in
      MainActor.assumeIsolated { tab?.harnessBody?.clearFreshConnectFailure() }
    }
  }
}
