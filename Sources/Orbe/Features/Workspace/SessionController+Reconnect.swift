import Foundation

extension SessionController {
  func whenListed(_ body: @escaping () -> Void) {
    if terminals.isListing { onFirstListed = body } else { body() }
  }

  func keep(_ tab: WorkspaceTab) {
    guard tab.activated, let body = tab.terminalBody, let index = store.workspaceIndex(of: tab)
    else { return }
    var kept = KeptTab(
      tabId: tab.id, workspaceId: workspaces[index].id, cwd: tab.cwd,
      openedByJob: tab.isJobTab ? true : nil)
    if case .live(let session, let report) = body.agentSlot {
      (kept.agent, kept.report) = (session, report)
    }
    do { body.terminal.keep(try kept.encoded()) } catch {
      NSLog("%@", "[terminal] failed to encode the state of tab \(tab.id): \(error)")
    }
  }

  func closeTerminals(of tabs: [WorkspaceTab]) {
    for body in tabs.compactMap(\.terminalBody) {
      if body.mayHaveShell, !terminals.canStartTerminals {
        closedBeforeConnecting.insert(body.tabId)
      }
      body.terminal.close()
    }
  }
}
