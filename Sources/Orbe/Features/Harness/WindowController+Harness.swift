import AppKit
import OrbeEditorCore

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

  var isTerminatingHarness: Bool {
    MainActor.assumeIsolated { harnessRuntime.isTerminating }
  }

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
    let (draft, inspection) = makeInitialDraft(for: ws)
    let tab = wire(
      WorkspaceTab(
        harnessConversationId: conversationId,
        cwd: initialCwd,
        group: group(for: initialCwd, in: ws),
        translucency: chromeTranslucency,
        binding: .fresh(draft: draft, environment: inspection.environment),
        explicitTitle: explicitTitle
      ))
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
      conversationId: conversationId,
      cwd: cwd,
      explicitTitle: explicitTitle,
      group: group(for: cwd, in: ws),
      in: ws
    )
    _ = store.insertTabUnselected(tab, intoWorkspaceAt: index)
    if index == activeWorkspace, ws.selectedTab === tab {
      renderSelection()
    } else {
      refreshChrome()
    }
    scheduleSave()
    return TabRef(workspaceIndex: index, tab: tab)
  }

  func makeDormantHarnessTab(
    conversationId: UUID,
    cwd: String,
    explicitTitle: String?,
    group: TabGroup,
    in workspace: Workspace
  ) -> WorkspaceTab {
    weak var weakTab: WorkspaceTab?
    let tab = WorkspaceTab(
      harnessConversationId: conversationId,
      cwd: cwd,
      group: group,
      translucency: chromeTranslucency,
      binding: .dormant,
      explicitTitle: explicitTitle,
      rebind: { [weak self, weak workspace] body in
        self?.rebindHarnessTab(body: body, tab: weakTab, workspace: workspace)
      }
    )
    weakTab = tab
    return wire(tab)
  }

  @MainActor
  private func rebindHarnessTab(
    body: HarnessTabBody,
    tab: WorkspaceTab?,
    workspace: Workspace?
  ) {
    loadAndBindConversation(body: body, tab: tab, workspace: workspace)
  }

  @MainActor
  func loadAndBindConversation(
    body: HarnessTabBody,
    tab: WorkspaceTab?,
    workspace: Workspace?
  ) {
    guard !body.isClosed, !isTerminatingHarness else { return }
    let id = body.conversationId.uuidString
    do {
      let saved = try harnessConversationStore.loadConversation(id: id)
      if body.isDormant {
        body.stash.load(try harnessConversationStore.loadStash(conversationId: id))
      }
      body.applySavedConversation(saved)
      startHarnessResumeIfNeeded(saved: saved, body: body, tab: tab, workspace: workspace)
    } catch HarnessStoreError.conversationNotFound {
      bindEmptyConversation(body: body, tab: tab, workspace: workspace)
    } catch HarnessStoreError.corruptConversation {
      body.binding = .unavailable(.corruptConversation)
    } catch HarnessStoreError.databaseUnavailable(let reason) {
      body.binding = .unavailable(.databaseUnavailable(reason))
    } catch {
      body.binding = .unavailable(.loadFailed(error.localizedDescription))
    }
  }

  @MainActor
  private func bindEmptyConversation(
    body: HarnessTabBody,
    tab: WorkspaceTab?,
    workspace: Workspace?
  ) {
    let resolvedWorkspace =
      workspace ?? tab.flatMap { t in store.workspaceIndex(of: t).map { workspaces[$0] } }
    let (draft, inspection) = makeInitialDraft(for: resolvedWorkspace)
    body.applyFreshDraft(draft, environment: inspection.environment)
  }

  func syncHarnessCwd(_ tab: WorkspaceTab?) {
    guard let tab else { return }
    let key = GitWorktreeRoot.root(of: tab.cwd)
    if key != tab.groupKey {
      moveToGroup(tab, key: key)
      _ = store.regroup(tab)
    }
    scheduleSave()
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
    for ref in store.allTabs() {
      ref.tab.harnessBody?.cancelResumeTask()
    }
    harnessRuntime.finalizeForTermination()
  }

  struct ControlTabLocation {
    let cwd: String
    let groupKey: String
    let needsGroupConvergence: Bool
  }

  func resolveControlLocation(for tab: WorkspaceTab) -> ControlTabLocation {
    guard !isTerminatingHarness, let body = tab.harnessBody, case .dormant = body.binding else {
      return ControlTabLocation(
        cwd: tab.cwd, groupKey: tab.group.key, needsGroupConvergence: false)
    }
    let savedCwd: String? = MainActor.assumeIsolated {
      try? harnessConversationStore.loadConversation(id: body.conversationId.uuidString).cwd
    }
    guard let savedCwd, savedCwd != tab.cwd else {
      return ControlTabLocation(
        cwd: tab.cwd, groupKey: tab.group.key, needsGroupConvergence: false)
    }
    let effectiveKey = GitWorktreeRoot.root(of: savedCwd)
    return ControlTabLocation(
      cwd: savedCwd, groupKey: effectiveKey, needsGroupConvergence: effectiveKey != tab.group.key)
  }

  func openInControlEditor(
    for tab: WorkspaceTab, in workspace: Workspace, location: ControlTabLocation, file url: URL
  ) throws {
    try openInControlEditor(
      for: tab, in: workspace, convergingGroup: location.needsGroupConvergence,
      prevalidate: {
        try prevalidateDormantOpenFile(
          url, for: tab, effectiveKey: location.groupKey, in: workspace)
      },
      open: { try $0.openFile(url) })
  }

  func openInControlEditor(
    for tab: WorkspaceTab, in workspace: Workspace, location: ControlTabLocation,
    diff key: EditorDiff.Key
  ) throws {
    try openInControlEditor(
      for: tab, in: workspace, convergingGroup: location.needsGroupConvergence,
      prevalidate: {
        try prevalidateDormantOpenDiff(
          key, for: tab, effectiveKey: location.groupKey, in: workspace)
      },
      open: { try $0.openDiff(key) })
  }

  private func openInControlEditor(
    for tab: WorkspaceTab,
    in workspace: Workspace,
    convergingGroup: Bool,
    prevalidate: () throws -> Void,
    open: (TabGroup) throws -> Void
  ) throws {
    if convergingGroup {
      try prevalidate()
      store.recordMaterialization(of: tab, in: workspace)
    }
    do {
      try open(tab.group)
    } catch {
      if convergingGroup {
        if statusModel.editingIndex != nil, workspace === current { endTabRename() }
        reconcileContent()
        refreshChrome()
      }
      throw error
    }
    showInEditor(tab)
    focusSelection()
  }

  private func prevalidateDormantOpenFile(
    _ url: URL, for tab: WorkspaceTab, effectiveKey: String, in workspace: Workspace
  ) throws {
    let resolved = url.resolvingSymlinksInPath()
    let dest = group(forKey: effectiveKey, in: workspace, excluding: tab)
    let hasSibling = workspace.tabs.contains { $0 !== tab && $0.group === tab.group }
    try MainActor.assumeIsolated {
      if dest?.editor.heldDocuments.contains(where: { $0.url == resolved }) == true
        || (!hasSibling && tab.group.editor.document(at: resolved) != nil)
      {
        return
      }
      _ = try EditorDocument.read(resolved)
      guard editorSurfaces.make() != nil, editorSurfaces.makeStack(.document) != nil else {
        throw EditorSurfaceError.noMetalDevice
      }
    }
  }

  private func prevalidateDormantOpenDiff(
    _ key: EditorDiff.Key, for tab: WorkspaceTab, effectiveKey: String, in workspace: Workspace
  ) throws {
    let dest = group(forKey: effectiveKey, in: workspace, excluding: tab)
    try MainActor.assumeIsolated {
      if dest?.editor.diff(in: key.kind.slot)?.id == key { return }
      guard editorSurfaces.makeStack(.thumbs) != nil,
        editorSurfaces.make() != nil,
        editorSurfaces.makeStack(.document) != nil
      else {
        throw EditorSurfaceError.noMetalDevice
      }
    }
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
