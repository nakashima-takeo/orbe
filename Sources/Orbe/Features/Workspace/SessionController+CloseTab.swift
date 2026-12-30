import Foundation

extension SessionController {
  func closeTab(_ tab: WorkspaceTab, origin: TabCloseOrigin) {
    guard !isTerminatingHarness, store.canClose(tab), let index = store.workspaceIndex(of: tab)
    else { return }
    let ws = workspaces[index]
    let outcome = store.removeTab(tab, origin: origin)
    guard outcome != .notFound else { return }
    closeConversations?([tab], ws, origin)
    switch outcome {
    case .notFound:
      return
    case .activeSelectionChanged:
      selectionDidChange()
    case .activeSelectionUnchanged:
      onChange?(.unselectedTabClosed)
    }
    finishClosing([tab], selected: nil)
    scheduleSave()
  }

  func closeWorkspace(_ index: Int, origin: TabCloseOrigin) {
    guard !isTerminatingHarness, workspaces.indices.contains(index) else { return }
    let ws = workspaces[index]
    let outcome = store.closeWorkspace(index, origin: origin)
    if case .invalid = outcome { return }
    onChange?(.workspaceRemoved(ws.id))
    closeConversations?(ws.tabs, ws, origin)
    MainActor.assumeIsolated {
      do {
        _ = try harnessRuntime.configStore.deleteWorkspaceData(workspaceId: ws.id)
      } catch {
        NSLog("%@", "[harness] failed to delete workspace config data: \(error)")
      }
    }
    onWorkspaceRemoved?(ws.id)
    let selected: WorkspaceTab?
    switch outcome {
    case .invalid:
      return
    case .activeChanged(let selectedTab):
      selected = selectedTab
      activateCurrent()
    case .backgroundChanged(let selectedTab):
      selected = selectedTab
      onChange?(.chromeChanged)
    }
    finishClosing(ws.tabs, selected: selected)
    onChange?(.workspaceListChanged(resetsToActive: origin == .gesture))
    scheduleSave()
    collectCustomSoundGarbage()
  }

  private func finishClosing(_ tabs: [WorkspaceTab], selected: WorkspaceTab?) {
    closeTerminals(of: tabs)
    onChange?(.tabsClosed(tabs))
    for tab in tabs.filter({ $0 !== selected }) + tabs.filter({ $0 === selected }) {
      tab.onEvent = nil
      ControlServer.shared.emit(.tabClosed(tabId: tab.id))
    }
  }

  private func closeTerminals(of tabs: [WorkspaceTab]) {
    for body in tabs.compactMap(\.terminalBody) {
      if body.mayHaveShell, !terminals.canStartTerminals {
        closedBeforeConnecting.insert(body.tabId)
      }
      body.terminal.close()
    }
  }
}
