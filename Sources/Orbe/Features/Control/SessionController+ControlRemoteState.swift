import Foundation
import OrbeRemoteWire

extension SessionController {
  func controlRemoteState() -> RemoteState {
    RemoteState(
      workspaces: workspaces.enumerated().map { order, workspace in
        RemoteState.Workspace(
          id: workspace.id, name: workspace.name, rootPath: workspace.rootPath, order: order)
      },
      tabs: workspaces.flatMap { workspace in
        workspace.tabs.enumerated().map { order, tab in
          remoteTab(tab, in: workspace, order: order)
        }
      },
      requests: MainActor.assumeIsolated { openRequests.map(\.row) })
  }

  private func remoteTab(
    _ tab: WorkspaceTab, in workspace: Workspace, order: Int
  ) -> RemoteState.Tab {
    let status = tab.agentStatus
    let queued = queuedInstructions(of: tab).map {
      RemoteState.QueuedInstruction(id: $0.id, text: String($0.text.prefix(200)))
    }
    return RemoteState.Tab(
      tabId: tab.id, workspaceId: workspace.id, order: order,
      title: tab.displayTitle(workspaceRoot: workspace.rootPath), kind: tab.kind.rawValue,
      agent: tab.agentName, agentState: status?.state,
      stateChangedAt: status.map { RemoteTimestamp($0.stateChangedAt) },
      message: status?.shownMessage?.resolve(with: localization), dormant: tab.isDormant,
      heldByJob: tab.harnessBody?.isHeldByJob == true, acceptsInstruction: tab.acceptsInstruction,
      queuedInstructions: queued.isEmpty ? nil : queued)
  }
}
