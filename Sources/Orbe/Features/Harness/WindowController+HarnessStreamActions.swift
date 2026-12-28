import AppKit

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
      loadInputHistory: { [weak self] cwd in
        guard let self else { return [] }
        return MainActor.assumeIsolated {
          (try? self.harnessConversationStore.loadInputHistory(cwd: cwd, limit: nil).map(\.text))
            ?? []
        }
      },
      loadCLICommands: { [weak self] kind, cwd in
        guard let self else { return [] }
        return MainActor.assumeIsolated {
          self.harnessConversationStore.loadCLICommands(kind: kind, cwd: cwd)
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
      },
      onAdjustTextZoom: { [weak self] in self?.harnessTextZoom.adjust($0) }
    )
    actions.onOpenFile = { [weak self, weak tab] request, cwd in
      guard let self, let tab else { return }
      MainActor.assumeIsolated { self.openHarnessFile(request, cwd: cwd, from: tab) }
    }
    bindPopoverActions(to: &actions, for: tab)
    bindFreshDraftActions(to: &actions, for: tab)
    return actions
  }

  private func bindPopoverActions(to actions: inout HarnessStreamActions, for tab: WorkspaceTab) {
    func opening(_ show: @escaping (WindowController, WorkspaceTab) -> Void) -> () -> Void {
      { [weak self, weak tab] in
        guard let self, let tab else { return }
        show(self, tab)
      }
    }
    actions.onOpenModelPalette = opening { $0.showHarnessModelPalette(for: $1) }
    actions.onOpenEffortPalette = opening { $0.showHarnessEffortPalette(for: $1) }
    actions.onOpenApprovalPolicyPalette = opening { $0.showHarnessApprovalPolicyPalette(for: $1) }
    actions.onOpenSessionsPalette = opening { $0.showHarnessSessionsPalette(for: $1) }
    actions.onOpenUsagePopover = opening { $0.showHarnessUsagePopover(for: $1) }
    actions.onOpenStashPopover = opening { $0.showHarnessStashPopover(for: $1) }
  }

  private func bindFreshDraftActions(to actions: inout HarnessStreamActions, for tab: WorkspaceTab)
  {
    actions.onSubmitFreshFirstInput = { [weak self, weak tab] input in
      guard let self, let tab else { return false }
      return MainActor.assumeIsolated { self.submitFreshFirstInput(input, for: tab) }
    }
    actions.onCancelFreshConnect = { [weak self, weak tab] in
      guard let self, let tab else { return }
      MainActor.assumeIsolated { self.cancelFreshHarnessConnect(for: tab) }
    }
    actions.onSetDraftModel = { [weak self, weak tab] model, kind in
      MainActor.assumeIsolated { self?.selectDraftModel(kind: kind, model: model, for: tab) }
    }
    actions.onClearConnectFailure = { [weak tab] in
      MainActor.assumeIsolated { tab?.harnessBody?.clearConnectFailure() }
    }
    actions.onTrustRepository = { [harnessConfigStore] scope in
      try MainActor.assumeIsolated { try harnessConfigStore.setRepositoryTrust(scope: scope) }
    }
  }

  @MainActor
  func selectDraftModel(kind: HarnessAgentKind, model: String?, for tab: WorkspaceTab?) {
    guard let body = tab?.harnessBody, body.draftConfig != nil else { return }
    body.updateFreshDraft({ $0.select(kind: kind, model: model) }, clearFailure: true)
    try? harnessConfigStore.recordManualSelection(kind: kind, model: body.draftConfig?.model)
  }
}
