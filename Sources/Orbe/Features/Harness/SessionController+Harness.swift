import Foundation

extension SessionController {
  typealias HarnessResumeConnector =
    @MainActor (HarnessSavedConversation, WorkspaceTab, Workspace, HarnessHubRegistry) async throws
    -> HarnessHub

  var harnessConversationStore: HarnessConversationStore { harnessRuntime.conversationStore }
  var harnessConfigStore: HarnessConfigStore { harnessRuntime.configStore }
  var harnessHubRegistry: HarnessHubRegistry { harnessRuntime.hubRegistry }
  var harnessAdapterResolver: HarnessAdapterResolver { harnessRuntime.adapterResolver }
  var harnessAdapterCoordinator: HarnessAdapterCoordinator { harnessRuntime.adapterCoordinator }

  func wireHarnessRuntime() {
    MainActor.assumeIsolated {
      harnessAdapterCoordinator.onAvailabilityChange = { [weak self] change in
        guard let self else { return [] }
        var retriedKinds: Set<HarnessAgentKind> = []
        self.harnessRuntime.performBatchedFallbackPolicyChanges {
          if change.replacedInstallation {
            for kind in change.kinds {
              self.harnessRuntime.invalidateAdapterConfiguration(for: kind, scope: .installation)
            }
          }
          retriedKinds = self.reconcileHarnessTabsAfterChange(
            .adapterAvailabilityChanged(change.kinds))
          self.harnessRuntime.notifyFallbackPolicyChanged(.adapterConfiguration(change.kinds))
        }
        return retriedKinds
      }
      harnessRuntime.onFallbackPolicyChanged = { [weak self] _ in
        self?.refreshFallbackUnavailableHarnessTabs()
      }
      harnessHubRegistry.onInquiryChange = { [weak self] in self?.inquiriesDidChange($0) }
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
  ) -> OpenedTab? {
    guard !isTerminatingHarness, workspaces.indices.contains(workspaceIndex),
      !store.containsHarnessConversation(conversationId)
    else { return nil }
    let ws = workspaces[workspaceIndex]
    let initialCwd = cwd ?? store.baseDirectory(inWorkspaceAt: workspaceIndex)
    let (draft, inspection) = makeInitialDraft(for: ws, cwd: initialCwd)
    let tab = wire(
      WorkspaceTab(
        id: tabIds.next(),
        harnessConversationId: conversationId,
        cwd: initialCwd,
        group: group(for: initialCwd, in: ws),
        binding: .fresh(draft: draft, environment: inspection.environment),
        explicitTitle: explicitTitle
      ), in: ws)
    return place(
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
    let tab = makeDormantHarnessTab(
      id: tabIds.next(),
      conversationId: conversationId,
      cwd: cwd,
      explicitTitle: explicitTitle,
      group: group(for: cwd, in: ws),
      in: ws
    )
    _ = store.insertTabUnselected(tab, intoWorkspaceAt: index)
    if index == activeWorkspace, activeTab === tab {
      selectionDidChange()
    } else {
      notify(.chromeChanged)
    }
    scheduleSave()
    return TabRef(workspaceIndex: index, tab: tab)
  }

  var needsDeferredHarnessShutdown: Bool {
    MainActor.assumeIsolated { harnessRuntime.needsDeferredShutdown }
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
    let tabs = store.allTabs().map(\.tab).filter { $0.harnessBody != nil }
    notify(.draftsFlushing(tabs))
    for body in tabs.compactMap(\.harnessBody) {
      body.cancelResumeTask()
      body.settleRewind()
    }
    harnessRuntime.finalizeForTermination()
  }

  func wireStashPersistence(of body: HarnessTabBody) {
    MainActor.assumeIsolated {
      let conversationStore = harnessConversationStore
      body.stash.onChange = { [weak body, weak conversationStore] items in
        guard let body, !body.pendingDraftRestoration.contains(.stash) else { return }
        conversationStore?.saveStash(items, scope: body.storageScope)
      }
      body.stash.moveFromComposer = { [weak body, weak conversationStore] items in
        guard let body, let conversationStore, conversationStore.isAvailable else { return true }
        guard !body.pendingDraftRestoration.contains(.stash) else { return false }
        return conversationStore.moveComposerDraftToStash(
          items, scope: body.storageScope,
          clearDraft: !body.pendingDraftRestoration.contains(.composer))
      }
    }
  }

  func wireQueue(of body: HarnessTabBody) {
    let conversation = QueuedConversation.harness(body.conversationId)
    body.savedQueue = { [queuedInstructions] in queuedInstructions.instructions(of: conversation) }
    body.saveQueue = { [queuedInstructions] in
      queuedInstructions.replace(conversation, with: $0)
    }
  }

  @MainActor
  func saveComposerDraft(_ text: String?, of body: HarnessTabBody) {
    guard !body.isClosed, body.rewind == nil, !body.pendingDraftRestoration.contains(.composer)
    else { return }
    harnessConversationStore.scheduleComposerDraftSave(text, scope: body.storageScope)
  }
}
