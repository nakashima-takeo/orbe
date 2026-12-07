import AppKit

/// ハーネスタブの生成・休眠復元・選択時 DB 再結合・確認シート・終了停止口。
extension WindowController {
  typealias HarnessResumeConnector =
    @MainActor (HarnessSavedConversation, WorkspaceTab, Workspace, HarnessHubRegistry) async throws
    -> HarnessHub

  static func openHarnessRuntime(
    for file: WorkspacesFile?
  ) -> (HarnessConversationStore, HarnessHubRegistry) {
    let heldIds: Set<String> =
      if let file {
        Set(
          file.workspaces.flatMap { ws in
            ws.tabs.compactMap { $0.conversationId?.uuidString }
          })
      } else {
        []
      }
    return MainActor.assumeIsolated {
      let store = HarnessConversationStore.open(
        pruneOnOpen: true,
        holding: heldIds,
        onFault: { NSLog("%@", "[harness] conversation store fault: \($0)") }
      )
      return (store, HarnessHubRegistry(store: store))
    }
  }

  var isTerminatingHarness: Bool {
    MainActor.assumeIsolated { harnessHubRegistry.isTerminating }
  }

  var hasAnyLiveHarnessEntries: Bool {
    MainActor.assumeIsolated { harnessHubRegistry.hasAnyLiveEntries }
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
        binding: .fresh,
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
    guard !body.isClosed else { return }
    do {
      let saved = try harnessConversationStore.loadConversation(id: body.conversationId.uuidString)
      body.applySavedConversation(saved)
      startHarnessResumeIfNeeded(saved: saved, body: body, tab: tab, workspace: workspace)
    } catch HarnessStoreError.conversationNotFound {
      body.binding = .fresh
    } catch HarnessStoreError.corruptConversation {
      body.binding = .unavailable(.corruptConversation)
    } catch HarnessStoreError.databaseUnavailable(let reason) {
      body.binding = .unavailable(.databaseUnavailable(reason))
    } catch {
      body.binding = .unavailable(.loadFailed(error.localizedDescription))
    }
  }

  @MainActor
  private func startHarnessResumeIfNeeded(
    saved: HarnessSavedConversation,
    body: HarnessTabBody,
    tab: WorkspaceTab?,
    workspace: Workspace?
  ) {
    guard let connector = harnessResumeConnector, !harnessHubRegistry.isTerminating else { return }
    body.resumeTask = Task { @MainActor [weak self, weak tab, weak workspace] in
      guard let self, let tab, let workspace, !Task.isCancelled,
        let body = tab.harnessBody, !body.isClosed, !self.harnessHubRegistry.isTerminating,
        self.store.workspaceIndex(of: tab) != nil
      else { return }
      do {
        let hub = try await connector(saved, tab, workspace, self.harnessHubRegistry)
        guard !Task.isCancelled, !body.isClosed, !self.harnessHubRegistry.isTerminating,
          self.store.workspaceIndex(of: tab) != nil
        else {
          self.harnessHubRegistry.beginShutdown(conversationId: hub.conversationId)
          return
        }
        body.attachHub(hub)
        body.resumeTask = nil
      } catch {
        body.resumeTask = nil
        if !Task.isCancelled, !body.isClosed {
          body.binding = .saved(saved, resumeError: error.localizedDescription)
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
      for ref in store.allTabs() {
        ref.tab.harnessBody?.cancelResumeTask()
      }
      harnessHubRegistry.markTerminating()
    }
  }

  @discardableResult
  func beginShutdownAllHarnesses() -> Task<Void, Never> {
    MainActor.assumeIsolated { harnessHubRegistry.beginShutdownAll() }
  }

  @MainActor
  func finalizeHarnessForTermination() {
    for ref in store.allTabs() {
      ref.tab.harnessBody?.cancelResumeTask()
    }
    harnessHubRegistry.forceImmediateShutdownForExit()
    harnessConversationStore.close()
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
