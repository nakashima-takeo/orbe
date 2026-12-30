import Foundation

extension SessionController {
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

  func select(_ selection: ScreenState.Selection) {
    select(selection, inWorkspaceAt: activeWorkspace)
  }

  func select(_ tab: WorkspaceTab) {
    guard let index = store.workspaceIndex(of: tab) else { return }
    select(.tab(tab), inWorkspaceAt: index)
  }

  func select(
    _ selection: ScreenState.Selection, inWorkspaceAt index: Int, inEditor: Bool = false
  ) {
    let switches = index != activeWorkspace
    let changes = switches || store.screen.selection(of: current) != selection
    guard store.recordSelection(selection, inWorkspaceAt: index, inEditor: inEditor) else { return }
    selectionDidChange(isRepeat: !changes)
    if switches { onChange?(.activeWorkspaceChanged) }
    if changes { scheduleSave() }
  }

  func setShowsEditor(_ shows: Bool) {
    store.setShowsEditor(shows)
    selectionDidChange(isRepeat: true)
  }

  func selectionDidChange(isRepeat: Bool = false) {
    let ws = current
    if let tab = activeTab { wakeTab(tab, in: ws) }
    onChange?(.selectionChanged(isRepeat: isRepeat))
    scheduleHiddenWakes(for: ws)
  }

  @discardableResult
  func wakeTab(_ tab: WorkspaceTab, in ws: Workspace) -> Bool {
    guard !isTerminatingHarness else { return false }
    if tab.harnessBody != nil, connectConversation == nil { return false }
    if tab.isTerminal, !tab.activated, !terminals.canStartTerminals {
      tab.terminalBody?.terminal.isAwaitingStart = true
      return true
    }
    let starts = !tab.activated
    guard store.recordMaterialization(of: tab, in: ws) else { return false }
    if starts { keep(tab) }
    return true
  }

  func wakeHidden(_ tab: WorkspaceTab, in ws: Workspace) {
    let wakes = wakeTab(tab, in: ws)
    onChange?(.layoutChanged(awakened: wakes ? tab : nil))
  }

  func scheduleHiddenWakes(for ws: Workspace) {
    guard nextHiddenWake(in: ws) != nil else { return }
    DispatchQueue.main.async { [weak self, weak ws] in
      guard let self, let ws, self.current === ws, let tab = self.nextHiddenWake(in: ws)
      else { return }
      self.wakeHidden(tab, in: ws)
      self.scheduleHiddenWakes(for: ws)
    }
  }

  private func nextHiddenWake(in ws: Workspace) -> WorkspaceTab? {
    guard !isTerminatingHarness, terminals.canStartTerminals else { return nil }
    return ws.tabs.first { $0.isTerminal && !$0.activated }
  }
}
