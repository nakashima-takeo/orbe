import AppKit

extension WindowController {
  func renderSelection(animated: Bool = false) {
    renderedEditorTab = editorShownTab
    if animated, let tab = activeTab {
      faces(of: tab.group).view.show(facesMode(of: tab.group), animated: true)
    }
    if statusModel.editingIndex != nil { endTabRename() }
    dismissTabAddMenuIfDetached()
    dismissHarnessPalettesIfDetached()
    if let tab = activeTab, !isTerminatingHarness { makeTerminalFace(of: tab) }
    reconcileContent()
    focusSelection()
    refreshChrome()
    if case .tab(let tab) = presentation, tab.harnessBody != nil {
      MainActor.assumeIsolated {
        if let target = harnessHost(of: tab)?.streamModel?.usageTarget {
          target.refresh(manual: false)
        } else {
          harnessUsageStore.refreshIfStale()
        }
      }
    }
    syncHomeScreen()
  }

  func focusSelection() {
    if model.overlay == .none {
      switch presentation {
      case .tab(let tab): focusFace(of: tab)
      case .editor(let tab), .peek(let tab): faces(of: tab.group).view.editor.focusEditor()
      case .empty: window.makeFirstResponder(nil)
      }
    }
    syncActiveHarnessFocus(firstResponder: window.firstResponder)
    syncExposedHarnessConfirmGuard()
  }
}
