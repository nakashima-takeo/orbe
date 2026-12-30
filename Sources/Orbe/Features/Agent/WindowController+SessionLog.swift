import AppKit
import OrbeSessionLog

extension WindowController {
  func recordSessionEvent(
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
    refreshChrome()
  }
}
