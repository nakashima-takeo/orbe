import Foundation
import OrbeSessionLog

extension SessionController {
  func wire(_ tab: WorkspaceTab, in workspace: Workspace) -> WorkspaceTab {
    lastEmittedTitles[tab.id] = tab.displayTitle(workspaceRoot: workspace.rootPath)
    tab.onEvent = { [weak self, weak tab] event in
      guard let self, let tab else { return }
      receive(event, from: tab)
    }
    tab.terminalBody?.holdsRequests = { [weak self, weak tab] in
      guard let self, let tab else { return false }
      return holdsRequests(in: tab)
    }
    tab.harnessBody.map(wireStashPersistence(of:))
    tab.harnessBody.map(wireQueue(of:))
    notify(.tabCreated(tab))
    scheduleSessionTitleSync()
    return tab
  }

  private func receive(_ event: TabEvent, from tab: WorkspaceTab) {
    if isTerminatingHarness, tab.harnessBody != nil, event.isAboutAgent { return }
    if let event = ControlEvent(event, tabId: tab.id, localization: localization) {
      ControlServer.shared.emit(event)
    }
    switch event {
    case .agentState, .needsAttention, .terminalStatusChanged: break
    case .agentChanged:
      keep(tab)
      reviewWait(of: tab)
      scheduleSessionTitleSync()
    case .awaitsInstruction: sendQueuedInstruction(to: tab)
    case .requestsEnded(let ended): requestsDidEnd(ended)
    case .hookReported:
      if let body = tab.terminalBody { sessionTitleTracker.refreshIfTracked(body) }
    case .exchangesReported(let reports): lastExchanges.record(reports)
    case .titleChanged: emitTitleIfChanged(of: tab)
    case .pwd:
      emitTitleIfChanged(of: tab)
      tabDidReportPwd(tab)
    case .identity(let transition, let date):
      recordSessionEvent(transition, at: date, of: tab)
      if case .closed(let conversation, _, _) = transition {
        forgetQueue(of: .terminal(conversation), leaving: tab)
      }
      scheduleSave()
    case .closeRequested: closeTab(tab, origin: .process)
    case .cwdSynced:
      emitTitleIfChanged(of: tab)
      syncHarnessCwd(tab)
    case .connectionChanged: MainActor.assumeIsolated { rescheduleFallbackRecoveryCheck() }
    }
    notify(.tab(event, tab))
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
    if key != tab.groupKey {
      let old = tab.group
      moveToGroup(tab, key: key)
      let reordered = store.regroup(tab) == activeWorkspace
      notify(.tabMoved(tab, from: old, reordered: reordered))
    }
    scheduleSave()
  }

  private func syncHarnessCwd(_ tab: WorkspaceTab) {
    let key = GitWorktreeRoot.root(of: tab.cwd)
    if key != tab.groupKey {
      moveToGroup(tab, key: key)
      _ = store.regroup(tab)
    }
    scheduleSave()
  }

  private func recordSessionEvent(
    _ transition: WorkspaceTab.IdentityTransition, at date: Date, of tab: WorkspaceTab
  ) {
    guard let ws = workspaces.first(where: { ws in ws.tabs.contains { $0 === tab } }) else {
      return
    }
    let kind: SessionEvent.Kind
    let agent: SessionEvent.Agent
    switch transition {
    case .opened(let identity):
      kind = .opened
      agent = identity
    case .closed(let identity, let origin, let reason):
      kind = .closed(
        origin: origin, reason: reason, title: tab.displayTitle(workspaceRoot: ws.rootPath))
      agent = identity
    }
    let event = SessionEvent(
      ts: date, kind: kind,
      workspace: SessionEvent.Workspace(name: ws.name, rootPath: ws.rootPath),
      cwd: tab.cwd, agent: agent)
    sessionLog.record(event)
    if event.closeOrigin != nil {
      closedAgentRecords.refresh([ClosedAgentRecords.Request(event)])
    }
  }
}
