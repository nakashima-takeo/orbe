import AppKit

extension WindowController {
  typealias HarnessResumeConnector =
    @MainActor (HarnessSavedConversation, WorkspaceTab, Workspace, HarnessHubRegistry) async throws
    -> HarnessHub

  var harnessConversationStore: HarnessConversationStore { harnessRuntime.conversationStore }
  var harnessConfigStore: HarnessConfigStore { harnessRuntime.configStore }
  var harnessHubRegistry: HarnessHubRegistry { harnessRuntime.hubRegistry }
  var harnessAdapterResolver: HarnessAdapterResolver { harnessRuntime.adapterResolver }
  var harnessAdapterManager: HarnessAdapterManager { harnessRuntime.adapterManager }
  var harnessAdapterCoordinator: HarnessAdapterCoordinator { harnessRuntime.adapterCoordinator }
  var harnessUsageStore: HarnessUsageStore { harnessRuntime.usageStore }

  var isTerminatingHarness: Bool { session.isTerminatingHarness }

  var hasAnyLiveHarnessEntries: Bool {
    MainActor.assumeIsolated { harnessHubRegistry.hasAnyLiveEntries }
  }

  var needsDeferredHarnessShutdown: Bool {
    MainActor.assumeIsolated { harnessRuntime.needsDeferredShutdown }
  }

  @discardableResult
  func pruneUnusedHarnessAdaptersOnLaunch() -> Task<Void, Never>? {
    MainActor.assumeIsolated { harnessRuntime.pruneUnusedAdaptersOnLaunch() }
  }

  func wireHarnessRuntime() {
    MainActor.assumeIsolated {
      harnessAdapterCoordinator.onAvailabilityChange = { [weak self] change in
        guard let self else { return [] }
        let retriedKinds = self.reconcileHarnessTabsAfterChange(
          .adapterAvailabilityChanged(change.kinds))
        self.harnessRuntime.notifyFallbackPolicyChanged(.adapterConfiguration(change.kinds))
        if change.replacedInstallation {
          for kind in change.kinds { self.harnessRuntime.invalidateAdapterConfiguration(for: kind) }
        }
        return retriedKinds
      }
      harnessRuntime.onFallbackPolicyChanged = { [weak self] _ in
        self?.refreshFallbackUnavailableHarnessTabs()
      }
      harnessAdapterCoordinator.onOperationsBecameIdle = { [weak self] in
        guard let self, self.model.settingsPalette == nil else { return }
        self.pendingAdapterRetryTab = nil
      }
      harnessRuntime.setCustomAdapterCommandProvider { [weak self] kind in
        guard let self else { return nil }
        let override =
          self.workspaces.indices.contains(self.activeWorkspace)
          ? self.current.settingsOverride : nil
        return self.settingsStore.effective(override: override)[
          SettingKeys.harnessAdapterCommand(for: kind)]
      }
      harnessRuntime.effectiveSettingsForWorkspace = { [weak self] workspaceId in
        guard let self else { return EffectiveSettings(SettingsLayer()) }
        let workspace = self.workspaces.first { $0.id == workspaceId }
        return self.settingsStore.effective(override: workspace?.settingsOverride)
      }
      harnessRuntime.conversationsInTabs = { [weak self] in
        guard let self, self.harnessRuntime.areSavedTabsKnown else { return nil }
        return self.store.openHarnessConversationIds
      }
      harnessConfigStore.workspaceRoots = { [weak self] in
        self?.workspaces.map(\.rootPath) ?? []
      }
      harnessRuntime.allWorkspaceSettings = { [weak self] in
        guard let self else { return [] }
        return self.workspaces.map {
          self.settingsStore.effective(override: $0.settingsOverride)
        }
      }
    }
  }

  @discardableResult
  func openHarnessTab(
    workspaceIndex: Int,
    cwd: String?,
    conversationId: UUID = UUID(),
    explicitTitle: String? = nil,
    selects: Bool = true
  ) -> SessionController.OpenedTab? {
    guard !isTerminatingHarness, workspaces.indices.contains(workspaceIndex),
      !store.containsHarnessConversation(conversationId)
    else { return nil }
    let ws = workspaces[workspaceIndex]
    let initialCwd = cwd ?? store.baseDirectory(inWorkspaceAt: workspaceIndex)
    let (draft, inspection) = makeInitialDraft(for: ws)
    let tab = session.wire(
      WorkspaceTab(
        id: session.tabIds.next(),
        harnessConversationId: conversationId,
        cwd: initialCwd,
        group: session.group(for: initialCwd, in: ws),
        binding: .fresh(draft: draft, environment: inspection.environment),
        explicitTitle: explicitTitle
      ))
    return session.place(
      tab, workspaceIndex: workspaceIndex, selection: selects ? .tab : .unselected)
  }

  @discardableResult
  func restoreDormantHarnessTab(
    cwd: String,
    conversationId: UUID,
    explicitTitle: String? = nil,
    intoWorkspaceAt index: Int
  ) -> TabRef? {
    guard !isTerminatingHarness, workspaces.indices.contains(index),
      !store.containsHarnessConversation(conversationId)
    else { return nil }
    let ws = workspaces[index]
    let tab = session.makeDormantHarnessTab(
      id: session.tabIds.next(),
      conversationId: conversationId,
      cwd: cwd,
      explicitTitle: explicitTitle,
      group: session.group(for: cwd, in: ws),
      in: ws
    )
    _ = store.insertTabUnselected(tab, intoWorkspaceAt: index)
    if index == activeWorkspace, activeTab === tab {
      session.selectionDidChange()
    } else {
      refreshChrome()
    }
    session.scheduleSave()
    return TabRef(workspaceIndex: index, tab: tab)
  }

  func hasActiveOrWaitingHarnessWork(_ tab: WorkspaceTab) -> Bool {
    guard let body = tab.harnessBody else { return false }
    return MainActor.assumeIsolated {
      harnessHubRegistry.hasActiveOrWaitingWork(conversationId: body.conversationId.uuidString)
    }
  }

  func activeOrWaitingHarnessCount(in workspace: Workspace) -> Int {
    workspace.tabs.count { hasActiveOrWaitingHarnessWork($0) }
  }

  func activeOrWaitingHarnessConversationCount() -> Int {
    MainActor.assumeIsolated { harnessHubRegistry.activeOrWaitingConversationCount }
  }

  func beginTerminationGuard() {
    MainActor.assumeIsolated {
      harnessRuntime.markTerminating()
      for ref in store.allTabs() {
        ref.tab.harnessBody?.cancelResumeTask()
      }
    }
  }

  @discardableResult
  func beginShutdownAllHarnesses() -> Task<Void, Never> {
    MainActor.assumeIsolated { harnessRuntime.beginShutdownAll() }
  }

  @MainActor
  func finalizeHarnessForTermination() {
    harnessRuntime.markTerminating()
    settleHarnessStashEditing()
    for ref in store.allTabs() {
      guard let body = ref.tab.harnessBody else { continue }
      harnessHost(of: ref.tab)?.streamModel?.flushComposerDraftForPersistence()
      body.cancelResumeTask()
    }
    harnessRuntime.finalizeForTermination()
  }

  func confirmCloseBusy(
    count: Int,
    jobs: HarnessCloseGate.WorkspaceJobs,
    scope: HarnessCloseGate.Scope,
    then proceed: @escaping () -> Void,
    onCancel: @escaping () -> Void
  ) {
    MainActor.assumeIsolated {
      HarnessCloseGate.closeAlert(
        count: count, jobs: jobs, scope: scope, language: localization.language
      )
      .beginSheetModal(for: window) { response in
        if HarnessCloseGate.shouldProceed(response) {
          proceed()
        } else {
          onCancel()
        }
      }
    }
  }
}
