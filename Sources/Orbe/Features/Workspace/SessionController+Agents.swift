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

  func launchAgent(_ agent: ResolvedAgent) {
    openTab(
      workspaceIndex: activeWorkspace, cwd: nil, command: AgentCatalog.startCommand(agent),
      env: agentLauncher.launchEnvironment)
  }

  func resumeSpawn(in workspace: Workspace) -> WorkspaceTab.ResumeSpawn {
    { [weak self, weak workspace] session in
      guard let self else { return nil }
      let custom = settingsStore.effective(override: workspace?.settingsOverride)
        .agentLaunchCommand(for: session.command)
      return agentLauncher.resumeSpawn(for: session, customCommand: custom)
    }
  }
}
