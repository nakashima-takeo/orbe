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
    let group = session.group(for: initialCwd, in: workspaces[workspaceIndex])
    let id = session.tabIds.next()
    let tab = wire(
      WorkspaceTab(
        id: id, cwd: initialCwd, group: group, terminal: terminals.makeTerminal(for: id),
        command: command, env: env, openedByJob: openedByJob,
        resumeSpawn: session.resumeSpawn(in: workspaces[workspaceIndex])))
    return place(tab, workspaceIndex: workspaceIndex, selection: selection)
  }

  @discardableResult
  func openResumedTab(
    _ agent: AgentSession, workspaceIndex: Int, cwd: String?, openedByJob: Bool
  ) -> OpenedTab? {
    guard !isTerminatingHarness, workspaces.indices.contains(workspaceIndex) else { return nil }
    let state = TabState(
      cwd: cwd ?? store.baseDirectory(inWorkspaceAt: workspaceIndex), agent: agent,
      openedByJob: openedByJob, explicitTitle: nil)
    let ws = workspaces[workspaceIndex]
    let tab = makeTab(
      id: session.tabIds.next(), from: state, group: session.group(for: state.cwd, in: ws), in: ws)
    return place(tab, workspaceIndex: workspaceIndex, selection: .tab)
  }

  func place(_ tab: WorkspaceTab, workspaceIndex: Int, selection: NewTabSelection) -> OpenedTab {
    let ws = workspaces[workspaceIndex]
    let isInFront = workspaceIndex == activeWorkspace
    if selection == .unselected {
      _ = store.insertTabUnselected(tab, intoWorkspaceAt: workspaceIndex)
      if isInFront, activeTab === tab { renderSelection() } else { wakeHidden(tab, in: ws) }
    } else {
      store.insertTab(tab, intoWorkspaceAt: workspaceIndex)
      if isInFront {
        select(.tab(tab), inWorkspaceAt: workspaceIndex, inEditor: selection == .editor)
      } else {
        wakeHidden(tab, in: ws)
      }
    }
    session.scheduleSave()
    return OpenedTab(tabId: tab.id, workspaceId: ws.id)
  }

  private func wakeHidden(_ tab: WorkspaceTab, in ws: Workspace) {
    mountTab(tab, in: ws)
    refreshChrome()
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
}
