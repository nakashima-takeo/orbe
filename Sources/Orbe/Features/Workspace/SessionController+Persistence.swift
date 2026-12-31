import Foundation

extension SessionController {
  func restore(from file: WorkspacesFile) {
    var restored: [Workspace] = []
    var selections: [UUID: ScreenState.Selection] = [:]
    var home: SessionStore.Home?
    var seenIds = Set<UUID>()
    var seenConversationIds = Set<UUID>()
    var seenTabIds = Set<Int>()
    for state in file.workspaces {
      let id = seenIds.insert(state.id).inserted ? state.id : UUID()
      let ws = Workspace(name: state.name, rootPath: state.rootPath, id: id)
      ws.lastUsedAt = state.lastUsedAt
      ws.settingsOverride = state.settingsOverride
      ws.lastWorktreeBase = state.lastWorktreeBase
      let (filteredTabs, activeIndex) = Self.deduplicateHarnessTabs(
        state.tabs, activeTab: state.activeTab, seen: &seenConversationIds)
      let keys = filteredTabs.map { GitWorktreeRoot.root(of: $0.cwd) }
      let homeKey =
        id == file.homeWorkspaceId ? GitWorktreeRoot.root(of: HomeFolder.url.path) : nil
      let groupStates = state.groupStates(keys: keys + [homeKey].compactMap { $0 })
      for (tab, key) in zip(filteredTabs, keys) {
        let savedId = tab.id.flatMap { seenTabIds.insert($0).inserted ? $0 : nil }
        let group =
          group(forKey: key, in: ws) ?? TabGroup(key: key, state: groupStates[key]?.editor)
        let restoredTab = makeTab(id: savedId ?? tabIds.next(), from: tab, group: group, in: ws)
        restoredTab.terminalBody?.mayHaveShell = savedId != nil
        ws.tabs.append(restoredTab)
      }
      if let activeIndex, ws.tabs.indices.contains(activeIndex) {
        selections[id] = .tab(ws.tabs[activeIndex])
      }
      if let homeKey {
        let group =
          group(forKey: homeKey, in: ws)
          ?? TabGroup(key: homeKey, state: groupStates[homeKey]?.editor)
        let tab = makeHomeTab(in: ws, group: group)
        if file.homeSelected == true { selections[id] = .tab(tab) }
        home = SessionStore.Home(workspaceId: id, tab: tab)
      }
      restored.append(ws)
    }
    store.load(
      workspaces: restored,
      activeWorkspace: min(max(0, file.activeWorkspace), restored.count - 1),
      selections: selections, home: home)
    activateCurrent()
  }

  private static func deduplicateHarnessTabs(
    _ tabs: [TabState], activeTab: Int, seen: inout Set<UUID>
  ) -> (tabs: [TabState], activeIndex: Int?) {
    var filtered: [TabState] = []
    var mappedActive: Int?
    var keptBeforeActive = 0
    for (index, tab) in tabs.enumerated() {
      if case .harness(let id) = tab.payload, !seen.insert(id).inserted {
        continue
      }
      if index == activeTab { mappedActive = filtered.count }
      if index < activeTab { keptBeforeActive += 1 }
      filtered.append(tab)
    }
    guard !filtered.isEmpty else { return ([], nil) }
    let target = mappedActive ?? keptBeforeActive
    return (filtered, min(max(0, target), filtered.count - 1))
  }

  func rememberWindowSize(_ size: WindowSize) {
    store.setWindowSize(size)
    scheduleSave()
  }

  func rememberWorktreeBase(_ base: String, in workspace: Workspace) {
    guard workspaces.contains(where: { $0 === workspace }) else { return }
    workspace.lastWorktreeBase = base
    scheduleSave()
  }

  func scheduleSave() {
    MainActor.assumeIsolated {
      saveDelay.run(after: 1.0) { [weak self] in self?.saveNow() }
    }
  }

  @discardableResult
  func flushSave() -> Bool {
    MainActor.assumeIsolated { saveDelay.cancel() }
    return saveNow()
  }

  @discardableResult
  private func saveNow() -> Bool {
    WorkspacePersistence.save(snapshotFile())
  }

  private func snapshotFile() -> WorkspacesFile {
    WorkspacesFile(
      version: WorkspacePersistence.version,
      activeWorkspace: activeWorkspace,
      workspaces: workspaces.map { ws in
        WorkspaceState(
          name: ws.name, rootPath: ws.rootPath,
          activeTab: store.screen.selectedTabIndex(in: ws) ?? 0,
          tabs: ws.tabs.map { $0.tabState() },
          groups: store.groups(in: ws).compactMap { $0.groupState() },
          lastUsedAt: ws.lastUsedAt, settingsOverride: ws.settingsOverride,
          lastWorktreeBase: ws.lastWorktreeBase, id: ws.id)
      },
      windowSize: store.screen.windowSize, homeWorkspaceId: store.home?.workspaceId,
      homeSelected: store.isHomeTabSelected ? true : nil)
  }
}
