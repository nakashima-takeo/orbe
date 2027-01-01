import Foundation

extension SessionController {
  func availableAgents(in workspace: Workspace) -> [ResolvedAgent] {
    let settings = settingsStore.effective(override: workspace.settingsOverride)
    return AgentCatalog.availableAgents(detected: agentLauncher.detectedAgents, settings: settings)
  }

  func resolveGUIAgentState(in workspace: Workspace) -> AgentLaunchResolution {
    let settings = settingsStore.effective(override: workspace.settingsOverride)
    return AgentLauncher.resolveGUIState(
      detected: agentLauncher.detectedAgents,
      settings: settings,
      hasResolvedCatalog: agentLauncher.hasResolvedCatalog
    )
  }

  func availableGUIAgents(in workspace: Workspace) -> [AgentLaunchOption] {
    resolveGUIAgentState(in: workspace).options
  }

  func resolveDefaultAgent(in workspace: Workspace) -> ResolvedAgent? {
    let settings = settingsStore.effective(override: workspace.settingsOverride)
    let available = AgentCatalog.availableAgents(
      detected: agentLauncher.detectedAgents, settings: settings)
    guard
      let command = AgentLauncher.resolveDefault(
        configured: settings[SettingKeys.defaultAgent], available: available.map(\.command))
    else { return nil }
    return available.first { $0.command == command }
  }

  @discardableResult
  func launchConversation(
    _ option: AgentLaunchOption, workspaceIndex: Int, cwd: String? = nil,
    firstInput: String? = nil, selection: NewTabSelection = .tab
  ) -> OpenedTab? {
    switch option {
    case .cli(let agent):
      launchAgent(
        agent, workspaceIndex: workspaceIndex, cwd: cwd, firstInput: firstInput,
        selection: selection)
    case .harness:
      launchHarnessTab(
        workspaceIndex: workspaceIndex, cwd: cwd, firstInput: firstInput, selection: selection)
    }
  }

  func launchAgent(
    _ agent: ResolvedAgent, workspaceIndex: Int, cwd: String?, firstInput: String?,
    selection: NewTabSelection = .tab, openedByJob: Bool = false
  ) -> OpenedTab? {
    guard workspaces.indices.contains(workspaceIndex) else { return nil }
    let folder = cwd ?? store.baseDirectory(inWorkspaceAt: workspaceIndex)
    return openTab(
      workspaceIndex: workspaceIndex, cwd: folder,
      command: AgentCatalog.startCommand(
        agent, trusting: agentLauncher.folderToTrust(for: agent, startingIn: folder),
        firstInput: firstInput),
      env: agentLauncher.launchEnvironment, selection: selection, openedByJob: openedByJob)
  }

  func resumeSpawn(in workspace: Workspace) -> WorkspaceTab.ResumeSpawn {
    { [weak self, weak workspace] session, folder in
      self?.resumeCommand(for: session, in: folder, of: workspace)
    }
  }

  func resumeCommand(
    for session: AgentSession, in folder: String, of workspace: Workspace?,
    firstInput: String? = nil
  ) -> WorkspaceTab.ResumeCommand? {
    let custom = settingsStore.effective(override: workspace?.settingsOverride)
      .agentLaunchCommand(for: session.command)
    return agentLauncher.resumeSpawn(
      for: session, in: folder, customCommand: custom, firstInput: firstInput)
  }
}
