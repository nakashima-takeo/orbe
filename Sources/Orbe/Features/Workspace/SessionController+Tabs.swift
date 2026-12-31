import Foundation

extension SessionController {
  struct OpenedTab {
    let tab: WorkspaceTab
    let workspaceId: UUID

    var tabId: Int { tab.id }
  }

  enum NewTabSelection {
    case tab
    case editor
    case unselected
  }

  func newTab() {
    openTab(workspaceIndex: activeWorkspace, cwd: nil)
  }

  @discardableResult
  func openTab(
    workspaceIndex: Int, cwd: String?, command: String? = nil, env: [String: String] = [:],
    selection: NewTabSelection = .tab, openedByJob: Bool = false
  ) -> OpenedTab? {
    guard !isTerminatingHarness, workspaces.indices.contains(workspaceIndex) else { return nil }
    let initialCwd = cwd ?? store.baseDirectory(inWorkspaceAt: workspaceIndex)
    let ws = workspaces[workspaceIndex]
    let group = group(for: initialCwd, in: ws)
    let id = tabIds.next()
    let tab = wire(
      WorkspaceTab(
        id: id, cwd: initialCwd, group: group, terminal: terminals.makeTerminal(for: id),
        command: command, env: env, openedByJob: openedByJob, resumeSpawn: resumeSpawn(in: ws)),
      in: ws)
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
      if isInFront, activeTab === tab { selectionDidChange() } else { wakeHidden(tab, in: ws) }
    } else {
      store.insertTab(tab, intoWorkspaceAt: workspaceIndex)
      if isInFront {
        select(.tab(tab), inWorkspaceAt: workspaceIndex, inEditor: selection == .editor)
      } else {
        wakeHidden(tab, in: ws)
      }
    }
    scheduleSave()
    return OpenedTab(tab: tab, workspaceId: ws.id)
  }

  @discardableResult
  func restoreDormantTab(_ state: TabState, intoWorkspaceAt index: Int) -> TabRef? {
    guard !isTerminatingHarness, workspaces.indices.contains(index) else { return nil }
    let ws = workspaces[index]
    let tab = makeTab(
      id: tabIds.next(), from: state, group: group(for: state.cwd, in: ws), in: ws)
    _ = store.insertTabUnselected(tab, intoWorkspaceAt: index)
    if index == activeWorkspace, activeTab === tab {
      selectionDidChange()
    } else {
      notify(.chromeChanged)
    }
    scheduleSave()
    return TabRef(workspaceIndex: index, tab: tab)
  }

  func makeTab(
    id: Int, from state: TabState, group: TabGroup, in workspace: Workspace
  ) -> WorkspaceTab {
    switch state.payload {
    case .terminal(let agent, let openedByJob):
      return wire(
        WorkspaceTab(
          id: id, restoringTerminalCwd: state.cwd, agent: agent, openedByJob: openedByJob,
          explicitTitle: state.explicitTitle, group: group,
          terminal: terminals.makeTerminal(for: id), resumeSpawn: resumeSpawn(in: workspace)),
        in: workspace)
    case .harness(let conversationId):
      return makeDormantHarnessTab(
        id: id, conversationId: conversationId, cwd: state.cwd,
        explicitTitle: state.explicitTitle, group: group, in: workspace)
    }
  }

  func renameTab(_ tab: WorkspaceTab, to name: String) {
    let trimmed = name.trimmingCharacters(in: .whitespaces)
    tab.explicitTitle = trimmed.isEmpty ? nil : trimmed
    notify(.chromeChanged)
    scheduleSave()
  }

  func moveTab(from: Int, to: Int) {
    guard store.moveTab(from: from, to: to) else { return }
    tabsDidReorder()
  }

  func moveSegment(containing from: Int, to: Int) {
    guard store.moveSegment(containing: from, to: to) else { return }
    tabsDidReorder()
  }

  private func tabsDidReorder() {
    notify(.tabsReordered)
    scheduleSave()
  }
}
