import AppKit

extension WindowController {
  struct OpenedTab {
    let tabId: Int
    let workspaceId: UUID
  }

  enum NewTabSelection {
    case tab
    case editor
    case unselected
  }

  @discardableResult
  func openTab(
    workspaceIndex: Int, cwd: String?, command: String? = nil, env: [String: String] = [:],
    selection: NewTabSelection = .tab, openedByJob: Bool = false
  ) -> OpenedTab? {
    guard !isTerminatingHarness, workspaces.indices.contains(workspaceIndex) else { return nil }
    let initialCwd = cwd ?? store.baseDirectory(inWorkspaceAt: workspaceIndex)
    let group = group(for: initialCwd, in: workspaces[workspaceIndex])
    let id = tabIds.next()
    let tab = wire(
      WorkspaceTab(
        id: id, cwd: initialCwd, group: group, terminal: terminals.makeTerminal(for: id),
        command: command, env: env, openedByJob: openedByJob,
        resumeSpawn: resumeSpawn(in: workspaces[workspaceIndex])))
    return place(tab, workspaceIndex: workspaceIndex, selection: selection)
  }

  @discardableResult
  func openResumedTab(
    _ session: AgentSession, workspaceIndex: Int, cwd: String?, openedByJob: Bool
  ) -> OpenedTab? {
    guard !isTerminatingHarness, workspaces.indices.contains(workspaceIndex) else { return nil }
    let state = TabState(
      cwd: cwd ?? store.baseDirectory(inWorkspaceAt: workspaceIndex), agent: session,
      openedByJob: openedByJob, explicitTitle: nil)
    let ws = workspaces[workspaceIndex]
    let tab = makeTab(
      id: tabIds.next(), from: state, group: group(for: state.cwd, in: ws), in: ws)
    return place(tab, workspaceIndex: workspaceIndex, selection: .tab)
  }

  func place(_ tab: WorkspaceTab, workspaceIndex: Int, selection: NewTabSelection) -> OpenedTab {
    let ws = workspaces[workspaceIndex]
    let isInFront = workspaceIndex == activeWorkspace
    if selection == .unselected {
      _ = store.insertTabUnselected(tab, intoWorkspaceAt: workspaceIndex)
      if isInFront, ws.selectedTab === tab { renderSelection() } else { wakeHidden(tab, in: ws) }
    } else {
      store.insertTab(tab, intoWorkspaceAt: workspaceIndex)
      if isInFront {
        select(.tab(tab), inWorkspaceAt: workspaceIndex, inEditor: selection == .editor)
      } else {
        wakeHidden(tab, in: ws)
      }
    }
    scheduleSave()
    return OpenedTab(tabId: tab.id, workspaceId: ws.id)
  }

  private func wakeHidden(_ tab: WorkspaceTab, in ws: Workspace) {
    mountTab(tab, in: ws)
    refreshChrome()
  }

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

  func launchGUIAgent(_ option: AgentLaunchOption) {
    switch option {
    case .cli(let agent):
      launchAgent(agent)
    case .harness:
      launchHarnessTab(workspaceIndex: activeWorkspace, cwd: nil, firstInput: nil)
    }
  }

  func launchAgent(_ agent: ResolvedAgent) {
    openTab(
      workspaceIndex: activeWorkspace, cwd: nil, command: AgentCatalog.startCommand(agent),
      env: agentLauncher.launchEnvironment)
  }

  func setDefaultAgent(_ command: String) {
    let scope: SettingsScope =
      current.settingsOverride?[SettingKeys.defaultAgent] != nil ? .workspace : .global
    applySetting(SettingChange(SettingKeys.defaultAgent, command), scope: scope)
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
}
