import AppKit
import OrbeSessionLog

extension WindowController {
  func controlSpawnAgent(
    command: String?, workspaceId: UUID?, cwd: String?, prompt: String?, openedByJob: Bool
  ) -> Result<AgentLaunch, ControlError> {
    if let rejection = ControlDirectory.rejection("cwd", cwd) { return .failure(rejection) }
    let firstInput = prompt.flatMap { $0.isEmpty ? nil : $0 }
    return resolveAgentLaunch(command: command, workspaceId: workspaceId).flatMap { target in
      launchAgentTab(
        target, command: AgentCatalog.startCommand(target.agent, firstInput: firstInput),
        cwd: cwd, startedWithInput: firstInput != nil, openedByJob: openedByJob)
    }
  }

  func controlResumeAgent(
    command: String, sessionId: String, workspaceId: UUID?, cwd: String?, openedByJob: Bool
  ) -> Result<AgentLaunch, ControlError> {
    if let rejection = ControlDirectory.rejection("cwd", cwd) { return .failure(rejection) }
    guard AgentSessionId.isSafe(sessionId) else {
      return .failure(ControlError(code: -32602, message: "invalid sessionId"))
    }
    guard AgentCatalog.profile(command) != nil else {
      return .failure(ControlError(code: -32602, message: "agent not detected: \(command)"))
    }
    if let workspaceId, !workspaces.contains(where: { $0.id == workspaceId }) {
      return .failure(ControlError(code: -32004, message: "workspace not found"))
    }

    let session = AgentSession(command: command, sessionId: sessionId)
    if let open = store.allTabs().first(where: {
      guard let terminal = $0.tab.terminalBody else { return false }
      return !terminal.isDormant && terminal.agentSlot.session == session
    }) {
      let openWorkspace = workspaces[open.workspaceIndex]
      let resolved = self.session.availableAgents(in: openWorkspace).first { $0.command == command }
      let state = open.tab.agentState
      return .success(
        AgentLaunch(
          tabId: open.tab.id, workspaceId: openWorkspace.id,
          command: command, agent: resolved,
          readyAsOpened: state == "idle" || state == "done"))
    }

    return resolveAgentLaunch(command: command, workspaceId: workspaceId).flatMap { target in
      if let refusal = startRefusal { return .failure(refusal) }
      guard
        let opened = self.session.openResumedTab(
          session, workspaceIndex: target.workspaceIndex, cwd: cwd, openedByJob: openedByJob)
      else {
        return .failure(ControlError(code: -32000, message: "spawn failed"))
      }
      return .success(
        AgentLaunch(tabId: opened.tabId, workspaceId: opened.workspaceId, agent: target.agent))
    }
  }

  private struct AgentLaunchTarget {
    let workspaceIndex: Int
    let agent: ResolvedAgent
  }

  private func resolveAgentLaunch(command: String?, workspaceId: UUID?) -> Result<
    AgentLaunchTarget, ControlError
  > {
    let index: Int
    if let workspaceId {
      guard let found = workspaces.firstIndex(where: { $0.id == workspaceId }) else {
        return .failure(ControlError(code: -32004, message: "workspace not found"))
      }
      index = found
    } else {
      index = activeWorkspace
    }

    let ws = workspaces[index]
    if let command {
      let available = session.availableAgents(in: ws)
      guard let agent = available.first(where: { $0.command == command }) else {
        return .failure(
          ControlError(code: -32602, message: "agent not detected: \(command)"))
      }
      return .success(AgentLaunchTarget(workspaceIndex: index, agent: agent))
    }

    guard let agent = session.resolveDefaultAgent(in: ws) else {
      return .failure(ControlError(code: -32000, message: "no agent detected"))
    }
    return .success(AgentLaunchTarget(workspaceIndex: index, agent: agent))
  }

  private func launchAgentTab(
    _ target: AgentLaunchTarget, command: String, cwd: String?, startedWithInput: Bool,
    openedByJob: Bool
  ) -> Result<AgentLaunch, ControlError> {
    if let refusal = startRefusal { return .failure(refusal) }
    guard
      let opened = session.openTab(
        workspaceIndex: target.workspaceIndex, cwd: cwd, command: command,
        env: agentLauncher.launchEnvironment, openedByJob: openedByJob)
    else {
      return .failure(ControlError(code: -32000, message: "spawn failed"))
    }
    return .success(
      AgentLaunch(
        tabId: opened.tabId, workspaceId: opened.workspaceId, agent: target.agent,
        startedWithInput: startedWithInput))
  }
}
