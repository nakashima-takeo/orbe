import Foundation
import os

extension SessionController {
  func closeTab(_ tab: WorkspaceTab, origin: TabCloseOrigin) {
    guard !isTerminatingHarness, store.canClose(tab), let index = store.workspaceIndex(of: tab)
    else { return }
    let ws = workspaces[index]
    let outcome = store.removeTab(tab, origin: origin)
    guard outcome != .notFound else { return }
    closeConversations(of: [tab], in: ws, origin: origin)
    switch outcome {
    case .notFound:
      return
    case .activeSelectionChanged:
      selectionDidChange()
    case .activeSelectionUnchanged:
      notify(.unselectedTabClosed)
    }
    finishClosing([tab], selected: nil)
    scheduleSave()
  }

  func closeWorkspace(_ index: Int, origin: TabCloseOrigin) {
    guard !isTerminatingHarness, workspaces.indices.contains(index) else { return }
    let ws = workspaces[index]
    let outcome = store.closeWorkspace(index, origin: origin)
    if case .invalid = outcome { return }
    notify(.workspaceRemoved(ws.id))
    closeConversations(of: ws.tabs, in: ws, origin: origin)
    MainActor.assumeIsolated {
      do {
        _ = try harnessRuntime.configStore.deleteWorkspaceData(workspaceId: ws.id)
      } catch {
        Log.harness.error(
          """
          failed to delete workspace config data: \(Log.errorSummary(error), privacy: .public) \
          (\(String(describing: error), privacy: .private))
          """)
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
      notify(.chromeChanged)
    }
    finishClosing(ws.tabs, selected: selected)
    notify(.workspaceListChanged(resetsToActive: origin == .gesture))
    scheduleSave()
    collectCustomSoundGarbage()
  }

  private func closeConversations(
    of tabs: [WorkspaceTab], in workspace: Workspace, origin: TabCloseOrigin
  ) {
    let bodies = tabs.compactMap { tab in tab.harnessBody.map { (tab, $0) } }
    guard !bodies.isEmpty else { return }
    notify(.draftsFlushing(bodies.map { $0.0 }))
    MainActor.assumeIsolated {
      for (tab, body) in bodies {
        let conversationId = body.conversationId.uuidString
        body.detachForClose()
        let heldByJob = harnessHubRegistry.isHeldByJob(conversationId: conversationId)
        if !heldByJob {
          harnessHubRegistry.beginShutdown(
            conversationId: conversationId,
            closure: HarnessConversationClosure(
              origin: origin.sessionLogOrigin,
              title: body.closureTitle(explicitTitle: tab.explicitTitle)),
            workspaceRootPath: workspace.rootPath.isEmpty ? nil : workspace.rootPath,
            matchingWorkspaceId: workspace.id
          )
        }
        harnessConversationStore.finalizeTabClose(
          conversationId: body.conversationId, isHeldByJob: heldByJob)
      }
      rescheduleFallbackRecoveryCheck()
    }
  }

  private func finishClosing(_ tabs: [WorkspaceTab], selected: WorkspaceTab?) {
    closeRequests(of: tabs)
    closeTerminals(of: tabs)
    notify(.tabsClosed(tabs))
    for tab in tabs.filter({ $0 !== selected }) + tabs.filter({ $0 === selected }) {
      tab.onEvent = nil
      lastEmittedTitles[tab.id] = nil
      ControlServer.shared.emit(.tabClosed(tabId: tab.id))
    }
    scheduleSessionTitleSync()
    let closed = Set(tabs.flatMap { $0.terminalBody?.conversations ?? [] })
    lastExchanges.remove(closed.subtracting(store.terminalConversations))
    for conversation in tabs.compactMap(\.queuedConversation) { forgetQueue(of: conversation) }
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
