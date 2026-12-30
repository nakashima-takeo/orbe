import AppKit

extension WindowController {
  func wire(_ tab: WorkspaceTab) -> WorkspaceTab {
    tab.onEvent = { [weak self, weak tab] event in
      guard let self, let tab else { return }
      receive(event, from: tab)
    }
    if let body = tab.harnessBody { wireHarnessBody(body, for: tab) }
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
      session.keep(tab)
      consumeVisibleTabDone()
      refreshChrome()
    case .needsAttention:
      if let notification = agentNotification(for: tab) { deliver(notification) }
    case .title: refreshChrome()
    case .pwd: tabDidReportPwd(tab)
    case .identity(let transition, let date):
      recordSessionEvent(transition, at: date, of: tab)
      session.scheduleSave()
    case .closeRequested: closeTab(tab, origin: .process)
    case .terminalStatusChanged: showTerminalStatus(of: tab)
    case .cwdSynced: syncHarnessCwd(tab)
    }
  }

  private func tabDidReportPwd(_ tab: WorkspaceTab) {
    let key = GitWorktreeRoot.root(of: tab.cwd)
    guard key != tab.groupKey else {
      refreshChrome()
      session.scheduleSave()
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
      session.scheduleSave()
    }
    releaseFacesOfRemovedGroups()
  }
}
