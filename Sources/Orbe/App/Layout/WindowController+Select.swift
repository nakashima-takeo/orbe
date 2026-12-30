import AppKit

extension WindowController {
  func nextTab() {
    guard let selection = store.nextSelection() else { return }
    select(selection)
  }
  func prevTab() {
    guard let selection = store.prevSelection() else { return }
    select(selection)
  }

  func select(_ index: Int) {
    guard current.tabs.indices.contains(index) else { return }
    select(.tab(current.tabs[index]))
  }

  func select(_ selection: Workspace.Selection) {
    select(selection, inWorkspaceAt: activeWorkspace)
  }

  func select(
    _ selection: Workspace.Selection, inWorkspaceAt index: Int, inEditor: Bool = false
  ) {
    let switches = index != activeWorkspace
    let changes = switches || current.selection != selection
    guard store.recordSelection(selection, inWorkspaceAt: index) else { return }
    editorShownTab = inEditor ? current.selectedTab : nil
    renderSelection(animated: !changes)
    if switches { applyActiveWorkspaceConfig() }
    if changes { scheduleSave() }
  }

  func renderSelection(animated: Bool = false) {
    let ws = current
    if let shown = editorShownTab, shown !== ws.selectedTab { editorShownTab = nil }
    if animated, let tab = ws.selectedTab {
      faces(of: tab.group).view.show(facesMode(of: tab.group), animated: true)
    }
    if statusModel.editingIndex != nil { endTabRename() }
    dismissTabAddMenuIfDetached()
    dismissHarnessPalettesIfDetached()
    if let tab = ws.selectedTab, wakeTab(tab, in: ws) { tab.terminalBody?.makeFace() }
    reconcileContent()
    focusSelection()
    consumeVisibleTabDone()
    refreshChrome()
    scheduleHiddenWakes(for: ws)
    if case .tab(let tab) = presentation, tab.harnessBody != nil {
      MainActor.assumeIsolated { harnessUsageStore.refreshIfStale() }
    }
    syncHomeScreen()
  }

  @discardableResult
  func wakeTab(_ tab: WorkspaceTab, in ws: Workspace) -> Bool {
    guard !isTerminatingHarness else { return false }
    if tab.isTerminal, !tab.activated, !terminals.canStartTerminals {
      tab.terminalBody?.terminal.isAwaitingStart = true
      return true
    }
    let starts = !tab.activated
    guard store.recordMaterialization(of: tab, in: ws) else { return false }
    if starts { keep(tab) }
    return true
  }

  func mountTab(_ tab: WorkspaceTab, in ws: Workspace) {
    guard wakeTab(tab, in: ws) else { return }
    if terminals.sizeInWindow == nil, let body = tab.terminalBody {
      // 端末の大きさは、画面の部品がウィンドウに載るまで決まらない。
      body.makeFace()
      reconcileTabFaces()
      let view = faces(of: tab.group).view
      if view.superview == nil {
        view.isHidden = true
        model.content.addSubview(view)
      }
    }
    reconcileContent()
  }

  func scheduleHiddenWakes(for ws: Workspace) {
    guard nextHiddenWake(in: ws) != nil else { return }
    DispatchQueue.main.async { [weak self, weak ws] in
      guard let self, let ws, self.current === ws, let tab = self.nextHiddenWake(in: ws)
      else { return }
      self.mountTab(tab, in: ws)
      self.scheduleHiddenWakes(for: ws)
    }
  }

  private func nextHiddenWake(in ws: Workspace) -> WorkspaceTab? {
    guard !isTerminatingHarness, terminals.canStartTerminals else { return nil }
    return ws.tabs.first { $0.isTerminal && !$0.activated }
  }

  func focusSelection() {
    if model.overlay == .none {
      switch presentation {
      case .tab(let tab): tab.focus(in: window)
      case .editor(let tab), .peek(let tab): faces(of: tab.group).view.editor.focusEditor()
      case .empty: window.makeFirstResponder(nil)
      }
    }
    syncActiveHarnessFocus(firstResponder: window.firstResponder)
    syncExposedHarnessConfirmGuard()
  }

}
