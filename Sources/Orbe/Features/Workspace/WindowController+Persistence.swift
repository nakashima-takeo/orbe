import AppKit

extension WindowController {
  func restore(from file: WorkspacesFile) {
    restoreWindowSize(file.windowSize)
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

  func makeTab(
    id: Int, from state: TabState, group: TabGroup, in workspace: Workspace
  ) -> WorkspaceTab {
    switch state.payload {
    case .terminal(let agent, let openedByJob):
      return wire(
        WorkspaceTab(
          id: id, restoringTerminalCwd: state.cwd, agent: agent, openedByJob: openedByJob,
          explicitTitle: state.explicitTitle, group: group,
          terminal: terminals.makeTerminal(for: id), resumeSpawn: resumeSpawn(in: workspace)))
    case .harness(let conversationId):
      return makeDormantHarnessTab(
        id: id, conversationId: conversationId, cwd: state.cwd,
        explicitTitle: state.explicitTitle, group: group, in: workspace)
    }
  }

  func resumeSpawn(in workspace: Workspace) -> WorkspaceTab.ResumeSpawn {
    { [weak self, weak workspace] session in
      guard let self else { return nil }
      let custom = settingsStore.effective(override: workspace?.settingsOverride)
        .agentLaunchCommand(for: session.command)
      return agentLauncher.resumeSpawn(for: session, customCommand: custom)
    }
  }

  @discardableResult
  func restoreDormantTab(_ state: TabState, intoWorkspaceAt index: Int) -> TabRef? {
    guard !isTerminatingHarness, workspaces.indices.contains(index) else { return nil }
    let ws = workspaces[index]
    let tab = makeTab(
      id: tabIds.next(), from: state, group: group(for: state.cwd, in: ws), in: ws)
    _ = store.insertTabUnselected(tab, intoWorkspaceAt: index)
    if index == activeWorkspace, activeTab === tab {
      renderSelection()
    } else {
      refreshChrome()
    }
    scheduleSave()
    return TabRef(workspaceIndex: index, tab: tab)
  }

  func windowDidResize(_ notification: Notification) {
    pinAuraController?.syncFrame()
    DispatchQueue.main.async { [weak self] in self?.refreshHarnessPopoverAnchor() }
    guard !isApplyingRestoredSize else { return }
    rememberedWindowSize = WindowSize(
      width: Double(window.frame.size.width), height: Double(window.frame.size.height))
    scheduleSave()
  }

  func restoreWindowSize(_ size: WindowSize?) {
    guard let size else { return }
    rememberedWindowSize = size
    let visible = (window.screen ?? NSScreen.main)?.visibleFrame.size
    let width = min(size.width, Double(visible?.width ?? .greatestFiniteMagnitude))
    let height = min(size.height, Double(visible?.height ?? .greatestFiniteMagnitude))
    isApplyingRestoredSize = true
    window.setFrame(
      NSRect(x: window.frame.origin.x, y: window.frame.origin.y, width: width, height: height),
      display: false)
    isApplyingRestoredSize = false
    window.contentView?.layoutSubtreeIfNeeded()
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
      windowSize: rememberedWindowSize, homeWorkspaceId: store.home?.workspaceId,
      homeSelected: store.isHomeTabSelected ? true : nil)
  }
}
