import AppKit
import OrbeEditorCore

/// ハーネスタブの生成・休眠復元・選択時 DB 再結合・確認シート・終了停止口。
extension WindowController {
  typealias HarnessResumeConnector =
    @MainActor (HarnessSavedConversation, WorkspaceTab, Workspace, HarnessHubRegistry) async throws
    -> HarnessHub

  var harnessConversationStore: HarnessConversationStore { harnessRuntime.conversationStore }
  var harnessConfigStore: HarnessConfigStore { harnessRuntime.configStore }
  var harnessHubRegistry: HarnessHubRegistry { harnessRuntime.hubRegistry }
  var harnessAdapterResolver: HarnessAdapterResolver { harnessRuntime.adapterResolver }
  var harnessAdapterManager: HarnessAdapterManager { harnessRuntime.adapterManager }

  var isTerminatingHarness: Bool {
    MainActor.assumeIsolated { harnessHubRegistry.isTerminating }
  }

  var hasAnyLiveHarnessEntries: Bool {
    MainActor.assumeIsolated { harnessHubRegistry.hasAnyLiveEntries }
  }

  var needsDeferredHarnessShutdown: Bool {
    MainActor.assumeIsolated { harnessRuntime.needsDeferredShutdown }
  }

  func pruneUnusedHarnessAdaptersOnLaunch() {
    MainActor.assumeIsolated { _ = harnessRuntime.pruneUnusedAdaptersOnLaunch() }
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
    let initialCwd = cwd ?? store.newTabCwd(inWorkspaceAt: workspaceIndex)
    let group = group(for: initialCwd, in: workspaces[workspaceIndex])
    let tab = wire(
      WorkspaceTab(
        harnessConversationId: conversationId,
        cwd: initialCwd,
        group: group,
        translucency: chromeTranslucency,
        binding: .fresh(),
        explicitTitle: explicitTitle
      ))
    return place(tab, workspaceIndex: workspaceIndex, selects: selects)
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
    do {
      let saved = try harnessConversationStore.loadConversation(id: body.conversationId.uuidString)
      body.applySavedConversation(saved)
      startHarnessResumeIfNeeded(saved: saved, body: body, tab: tab, workspace: workspace)
    } catch HarnessStoreError.conversationNotFound {
      body.binding = .fresh()
      startNewHarnessIfNeeded(body: body, tab: tab, workspace: workspace)
    } catch HarnessStoreError.corruptConversation {
      body.binding = .unavailable(.corruptConversation)
    } catch HarnessStoreError.databaseUnavailable(let reason) {
      body.binding = .unavailable(.databaseUnavailable(reason))
    } catch {
      body.binding = .unavailable(.loadFailed(error.localizedDescription))
    }
  }

  @MainActor
  func startHarnessResumeIfNeeded(
    saved: HarnessSavedConversation,
    body: HarnessTabBody,
    tab: WorkspaceTab?,
    workspace: Workspace?
  ) {
    guard !body.isClosed, !harnessHubRegistry.isTerminating else { return }
    body.binding = .saved(saved, failure: nil)
    let registry = harnessHubRegistry
    let customConnector = harnessResumeConnector
    body.beginConnectTask { token in
      Task { @MainActor [weak self, weak tab, weak workspace] in
        defer { tab?.harnessBody?.finishConnectTask(token: token) }
        guard let self, let startTab = tab, let startWorkspace = workspace,
          let currentBody = startTab.harnessBody, !Task.isCancelled, !currentBody.isClosed,
          !registry.isTerminating, self.store.workspaceIndex(of: startTab) != nil
        else { return }
        do {
          let hub: HarnessHub
          if let customConnector {
            hub = try await customConnector(saved, startTab, startWorkspace, registry)
          } else {
            hub = try await self.defaultResumeHarness(
              saved: saved, workspace: startWorkspace, registry: registry)
          }
          guard let attachedBody = startTab.harnessBody, !Task.isCancelled, !attachedBody.isClosed,
            !registry.isTerminating, self.store.workspaceIndex(of: startTab) != nil,
            hub.conversationId == attachedBody.conversationId.uuidString,
            registry.activeHub(for: hub.conversationId) === hub
          else {
            registry.beginShutdown(hub: hub)
            return
          }
          attachedBody.attachHub(hub)
        } catch {
          if let failedBody = startTab.harnessBody, !Task.isCancelled, !failedBody.isClosed {
            failedBody.binding = .saved(saved, failure: .from(error))
          }
        }
      }
    }
  }

  /// DB 正本の `cwd` と `workspaces.json` キャッシュの乖離を連・保存へ収束させる。
  /// `renderSelection()` / `mountTab()` の `reconcileContent()` 直前に同期実行される。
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
      harnessRuntime.cancelLaunchPrune()
      for ref in store.allTabs() {
        ref.tab.harnessBody?.cancelResumeTask()
      }
      harnessHubRegistry.markTerminating()
    }
  }

  @discardableResult
  func beginShutdownAllHarnesses() -> Task<Void, Never> {
    MainActor.assumeIsolated { harnessRuntime.beginShutdownAll() }
  }

  @MainActor
  func finalizeHarnessForTermination() {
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

  /// 休眠ハーネスタブの `open_file` / `open_diff` 用に、副作用なしで DB 正本 `cwd` と実効連キーを解決する。
  /// DB 利用不可・破損・未発見時および終了確定後はキャッシュへフォールバックする。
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
      if dest?.editor.diff(on: key.kind.screen)?.id == key { return }
      guard editorSurfaces.makeStack(.thumbs) != nil,
        editorSurfaces.make() != nil,
        editorSurfaces.makeStack(.document) != nil
      else {
        throw EditorSurfaceError.noMetalDevice
      }
    }
  }

  func confirmCloseBusyHarness(
    count: Int,
    scope: HarnessCloseGate.Scope,
    then proceed: @escaping () -> Void,
    onCancel: @escaping () -> Void
  ) {
    MainActor.assumeIsolated {
      HarnessCloseGate.closeAlert(count: count, scope: scope, language: localization.language)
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
