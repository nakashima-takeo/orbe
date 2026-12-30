import Foundation
import OrbeSessionLog

extension SessionController {
  func wire(_ tab: WorkspaceTab) -> WorkspaceTab {
    tab.onEvent = { [weak self, weak tab] event in
      guard let self, let tab else { return }
      receive(event, from: tab)
    }
    tab.harnessBody.map(wireStashPersistence(of:))
    onChange?(.tabCreated(tab))
    return tab
  }

  private func receive(_ event: TabEvent, from tab: WorkspaceTab) {
    if isTerminatingHarness, tab.harnessBody != nil, event.isAboutAgent { return }
    if let event = ControlEvent(event, tabId: tab.id, localization: localization) {
      ControlServer.shared.emit(event)
    }
    switch event {
    case .agentState, .needsAttention, .title, .terminalStatusChanged: break
    case .agentChanged: keep(tab)
    case .pwd: tabDidReportPwd(tab)
    case .identity(let transition, let date):
      recordSessionEvent(transition, at: date, of: tab)
      scheduleSave()
    case .closeRequested: closeTab(tab, origin: .process)
    case .cwdSynced: syncHarnessCwd(tab)
    case .connectionChanged: MainActor.assumeIsolated { rescheduleFallbackRecoveryCheck() }
    }
    onChange?(.tab(event, tab))
  }

  private func tabDidReportPwd(_ tab: WorkspaceTab) {
    let key = GitWorktreeRoot.root(of: tab.cwd)
    if key != tab.groupKey {
      let old = tab.group
      moveToGroup(tab, key: key)
      let reordered = store.regroup(tab) == activeWorkspace
      onChange?(.tabMoved(tab, from: old, reordered: reordered))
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
    sessionLog.record(
      SessionEvent(
        ts: date, kind: kind,
        workspace: SessionEvent.Workspace(name: ws.name, rootPath: ws.rootPath),
        cwd: tab.cwd, agent: agent))
  }
}
