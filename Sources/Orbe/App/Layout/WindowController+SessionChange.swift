import AppKit

extension WindowController {
  func wireSession() {
    session.onChange = { [weak self] in self?.receive($0) }
    session.closeConversations = { [weak self] in
      self?.closeHarnessConversations(of: $0, in: $1, origin: $2)
    }
    agentLauncher.onDetect = { [weak self] in self?.agentDetectionDidFinish($0) }
  }

  private func receive(_ change: SessionChange) {
    switch change {
    case .tab(let event, let tab): show(event, of: tab)
    case .tabCreated(let tab): makeHarnessFace(of: tab)
    case .selectionChanged(let isRepeat): renderSelection(animated: isRepeat)
    case .activeWorkspaceChanged: applyActiveWorkspaceConfig()
    case .layoutChanged(let awakened):
      awakened.map(mountToSettleTerminalSize)
      reconcileContent()
      refreshChrome()
    case .unselectedTabClosed:
      endTabRenameIfDetached()
      reconcileContent()
      refreshChrome()
    case .tabsReordered:
      endTabRenameIfDetached()
      refreshChrome()
    case .chromeChanged: refreshChrome()
    case .groupsMerging(let old, let dest): faces(of: dest).absorb(faces(of: old))
    case .groupRekeyed(let group): faces(of: group).groupDidRekey()
    case .tabMoved(let tab, let old, let reordered):
      tabDidMove(tab, from: old, reordered: reordered)
    case .terminalsReplaced(let tabs):
      releaseTabFaces(of: tabs)
      reconcileTabFaces()
    case .tabsClosed(let tabs):
      releaseTabFaces(of: tabs)
      releaseFacesOfRemovedGroups()
    case .workspaceRemoved(let id): dismissSettingsPaletteIfBound(to: id)
    case .workspaceListChanged(let resetsToActive): reloadPalette(resetToActive: resetsToActive)
    case .settingApplied(let change, let scope, let target):
      settingDidApply(change, scope: scope, target: target)
    case .draftsFlushing(let tabs): settleHarnessDrafts(of: tabs)
    case .homeAdvanced(let tab, let input, let needsDraftSave):
      homeDidAdvance(from: tab, sending: input, needsDraftSave: needsDraftSave)
    case .harnessReconciled:
      if let activeTab { syncOpenHarnessPalettes(for: activeTab) }
    case .tabsListed: model.worktreePaletteProvider?.tabsListed()
    case .terminalsReopened: terminalsDidReopen()
    }
  }

  private func show(_ event: TabEvent, of tab: WorkspaceTab) {
    switch event {
    case .agentState, .closeRequested: break
    case .agentChanged:
      consumeVisibleTabDone()
      refreshChrome()
    case .needsAttention:
      if let notification = agentNotification(for: tab) { deliver(notification) }
    case .title, .pwd, .identity: refreshChrome()
    case .terminalStatusChanged: showTerminalStatus(of: tab)
    case .cwdSynced: releaseFacesOfRemovedGroups()
    }
  }

  private func mountToSettleTerminalSize(_ tab: WorkspaceTab) {
    guard terminals.sizeInWindow == nil, tab.isTerminal else { return }
    // 端末の大きさは、画面の部品がウィンドウに載るまで決まらない。
    makeTerminalFace(of: tab)
    reconcileTabFaces()
    let view = faces(of: tab.group).view
    if view.superview == nil {
      view.isHidden = true
      model.content.addSubview(view)
    }
  }

  private func tabDidMove(_ tab: WorkspaceTab, from old: TabGroup, reordered: Bool) {
    let restoreSearchFocus = surfaceView(of: tab)?.searchBar?.fieldFocusRestorer()
    reconcileContent()
    if tab.group !== old, tab === activeTab { (restoreSearchFocus ?? focusSelection)() }
    releaseFacesOfRemovedGroups()
    if reordered { endTabRenameIfDetached() }
    refreshChrome()
  }
}
