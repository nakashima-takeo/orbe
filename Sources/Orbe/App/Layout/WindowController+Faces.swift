import AppKit

extension WindowController {
  enum Presentation {
    case empty
    case tab(WorkspaceTab)
    case editor(WorkspaceTab)
    case peek(WorkspaceTab)
  }

  var presentation: Presentation {
    switch store.screen.selection(of: current) {
    case .empty: .empty
    case .tab(let tab):
      if !store.screen.showsEditor {
        .tab(tab)
      } else if optionHold.isHolding, tab === renderedEditorTab {
        .peek(tab)
      } else {
        .editor(tab)
      }
    }
  }

  func facesMode(of group: TabGroup) -> GroupFacesView.Mode {
    switch presentation {
    case .editor(let tab) where tab.group === group: .editor
    case .peek(let tab) where tab.group === group: .peek
    default: .tab
    }
  }

  var chromeLocation: WorkspaceTab.Location? {
    switch presentation {
    case .tab(let tab): store.isHomeTab(tab) ? nil : .cwd(tab.cwd)
    case .editor(let tab), .peek(let tab): faces(of: tab.group).editorLocation
    case .empty: nil
    }
  }

  var visibleTab: WorkspaceTab? {
    guard window.isKeyWindow else { return nil }
    switch presentation {
    case .tab(let tab), .peek(let tab): return tab
    case .editor, .empty: return nil
    }
  }

  func consumeVisibleTabDone() { visibleTab?.consumeDoneState() }

  var allowsPeek: Bool {
    guard window.isKeyWindow, model.overlay == .none else { return false }
    if case .editor = presentation { return true }
    return false
  }

  func optionHoldDidChange() {
    switch presentation {
    case .editor(let tab), .peek(let tab):
      faces(of: tab.group).view.show(facesMode(of: tab.group), animated: true)
      consumeVisibleTabDone()
    case .tab, .empty: break
    }
  }

  @discardableResult
  private func openRootEditorTab() -> WorkspaceTab? {
    guard
      session.openTab(workspaceIndex: activeWorkspace, cwd: nil, selection: .editor) != nil
    else { return nil }
    return activeTab
  }

  func toggleEditorFace() {
    guard activeTab != nil else {
      openRootEditorTab()
      return
    }
    session.setShowsEditor(!store.screen.showsEditor)
  }

  func showInEditor(_ tab: WorkspaceTab) {
    guard editorShownTab !== tab, let index = store.workspaceIndex(of: tab) else {
      return
    }
    session.select(.tab(tab), inWorkspaceAt: index, inEditor: true)
  }

  func enterReference(_ reference: FileReference) {
    guard let tab = editorShownTab, let body = tab.terminalBody else {
      SystemBeep.ring()
      return
    }
    session.select(.tab(tab))
    surfaceView(of: tab)?.surface?.paste(reference.terminalInput(from: body.cwd))
  }

  func findInProject() {
    if let tab = activeTab {
      let pane = faces(of: tab.group).view.editor
      let seed = pane.projectSearchSeed()
      showInEditor(tab)
      pane.showProjectSearch(seed: seed)
    } else if let tab = openRootEditorTab() {
      faces(of: tab.group).view.editor.showProjectSearch(seed: nil)
    }
  }
}
