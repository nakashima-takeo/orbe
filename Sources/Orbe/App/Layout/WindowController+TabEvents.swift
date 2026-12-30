import AppKit

extension WindowController {
  func wire(_ tab: WorkspaceTab, in workspace: Workspace) -> WorkspaceTab {
    lastEmittedTitles[tab.id] = tab.displayTitle(workspaceRoot: workspace.rootPath)
    tab.onEvent = { [weak self, weak tab] event in
      guard let self, let tab else { return }
      receive(event, from: tab)
    }
    if let body = tab.harnessBody { wireHarnessBody(body, for: tab) }
    scheduleSessionTitleSync()
    return tab
  }

  private func receive(_ event: TabEvent, from tab: WorkspaceTab) {
    if isTerminatingHarness, tab.harnessBody != nil, event.isAboutAgent { return }
    if let event = ControlEvent(event, tabId: tab.id, localization: localization) {
      ControlServer.shared.emit(event)
    }
    switch event {
    case .agentState: break
    case .agentChanged:
      keep(tab)
      consumeVisibleTabDone()
      refreshChrome()
      scheduleSessionTitleSync()
    case .needsAttention:
      if let notification = agentNotification(for: tab) { deliver(notification) }
    case .hookReported:
      if let body = tab.terminalBody { sessionTitleTracker?.refreshIfTracked(body) }
    case .titleChanged:
      emitTitleIfChanged(of: tab)
      refreshChrome()
    case .pwd:
      emitTitleIfChanged(of: tab)
      tabDidReportPwd(tab)
    case .identity(let transition, let date):
      recordSessionEvent(transition, at: date, of: tab)
      scheduleSave()
    case .closeRequested: closeTab(tab, origin: .process)
    case .terminalStatusChanged: showTerminalStatus(of: tab)
    case .cwdSynced:
      emitTitleIfChanged(of: tab)
      refreshChrome()
      syncHarnessCwd(tab)
    }
  }

  func emitTitleIfChanged(of tab: WorkspaceTab) {
    guard let index = store.workspaceIndex(of: tab) else { return }
    let title = tab.displayTitle(workspaceRoot: workspaces[index].rootPath)
    guard title != lastEmittedTitles.updateValue(title, forKey: tab.id) else { return }
    ControlServer.shared.emit(.title(tabId: tab.id, title: title))
  }

  func syncLastEmittedTitles(in workspace: Workspace) {
    for tab in store.allTabs(in: workspace) {
      lastEmittedTitles[tab.id] = tab.displayTitle(workspaceRoot: workspace.rootPath)
    }
  }

  private func tabDidReportPwd(_ tab: WorkspaceTab) {
    let key = GitWorktreeRoot.root(of: tab.cwd)
    guard key != tab.groupKey else {
      refreshChrome()
      scheduleSave()
      return
    }
    let old = tab.group
    let restoreSearchFocus = surfaceView(of: tab)?.searchBar?.fieldFocusRestorer()
    moveToGroup(tab, key: key)
    let reordered = store.regroup(tab) == activeWorkspace
    reconcileContent()
    if tab.group !== old, tab === activeTab { (restoreSearchFocus ?? focusSelection)() }
    if reordered {
      tabsDidReorder()
    } else {
      refreshChrome()
      scheduleSave()
    }
    releaseFacesOfRemovedGroups()
  }
}
