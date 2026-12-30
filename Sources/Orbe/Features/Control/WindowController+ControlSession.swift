import AppKit
import OrbeSessionLog

extension WindowController {
  func controlRestoreSessions(sessionIds: [String], openedByJob: Bool) -> Result<Any, ControlError>
  {
    guard !isTerminatingHarness else {
      return .failure(ControlServer.applicationTerminating)
    }
    var present = store.presentSessionIds
    var results: [[String: Any]] = []
    for id in sessionIds {
      guard let last = sessionLog.lastEvent(sessionId: id) else {
        results.append(["sessionId": id, "status": "unknown"])
        continue
      }
      guard !present.contains(id) else {
        results.append(["sessionId": id, "status": "already-present"])
        continue
      }
      let index =
        workspaces.firstIndex { $0.rootPath == last.workspace.rootPath }
        ?? store.appendWorkspace(name: last.workspace.name, rootPath: last.workspace.rootPath)
      guard
        let restored = session.restoreDormantTab(
          TabState(
            cwd: last.cwd,
            agent: AgentSession(command: last.agent.command, sessionId: last.agent.sessionId),
            openedByJob: openedByJob, explicitTitle: nil),
          intoWorkspaceAt: index)
      else {
        return .failure(ControlServer.applicationTerminating)
      }
      present.insert(id)
      results.append([
        "sessionId": id, "status": "restored", "workspaceId": workspaces[index].id.uuidString,
        "tabId": restored.tab.id,
      ])
    }
    return .success(["results": results])
  }
}
