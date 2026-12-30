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
    if selection == .unselected {
      _ = store.insertTabUnselected(tab, intoWorkspaceAt: workspaceIndex)
      wakeUnselected(tab, inWorkspaceAt: workspaceIndex)
    } else {
      store.insertTab(tab, intoWorkspaceAt: workspaceIndex)
      if workspaceIndex == activeWorkspace {
        select(.tab(tab), inWorkspaceAt: workspaceIndex, inEditor: selection == .editor)
      } else {
        wakeBackgroundTab(tab, in: ws)
      }
    }
    scheduleSave()
    return OpenedTab(tabId: tab.id, workspaceId: ws.id)
  }

  private func wakeUnselected(_ tab: WorkspaceTab, inWorkspaceAt index: Int) {
    let ws = workspaces[index]
    guard index == activeWorkspace else { return wakeBackgroundTab(tab, in: ws) }
    if ws.selectedTab === tab { return renderSelection() }
    mountTab(tab, in: ws)
    refreshChrome()
  }

  private func wakeBackgroundTab(_ tab: WorkspaceTab, in ws: Workspace) {
    if tab.isTerminal {
      materializeOffscreen(tab, in: ws)
    } else {
      mountTab(tab, in: ws)
      refreshChrome()
    }
  }

  private func materializeOffscreen(_ tab: WorkspaceTab, in ws: Workspace) {
    guard wakeTab(tab, in: ws) else { return }
    refreshChrome()
    reconcileContent()
    let view = tab.group.view
    view.isHidden = true
    fitToContent(view)
    tab.group.materialize()
    model.content.addSubview(view)
    view.removeFromSuperview()
  }

  func configureAgentDefaults() {
    agentLauncher.effectiveSettings = { [weak self] in
      self?.activeEffectiveSettings() ?? EffectiveSettings(SettingsLayer())
    }
    agentLauncher.onSetDefault = { [weak self] command in self?.setDefaultAgent(command) }
    agentLauncher.onSetGlobalDefault = { [weak self] command in
      self?.applySetting(SettingChange(SettingKeys.defaultAgent, command), scope: .global)
    }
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

  func launchGUIAgent(_ option: AgentLaunchOption, env: [String: String]) {
    switch option {
    case .cli(let agent):
      launchAgent(agent, env: env)
    case .harness:
      launchHarnessTab(workspaceIndex: activeWorkspace, cwd: nil, firstInput: nil)
    }
  }

  func launchAgent(_ agent: ResolvedAgent, env: [String: String]) {
    openTab(
      workspaceIndex: activeWorkspace, cwd: nil, command: AgentCatalog.startCommand(agent), env: env
    )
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
