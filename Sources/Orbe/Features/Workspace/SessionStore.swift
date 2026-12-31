import Foundation
import OrbeSessionLog

enum TabCloseOrigin {
  case gesture
  case process
  case controlAPI

  var sessionLogOrigin: SessionEvent.CloseOrigin {
    switch self {
    case .gesture: return .gesture
    case .process: return .process
    case .controlAPI: return .controlAPI
    }
  }
}

struct TabRef {
  let workspaceIndex: Int
  let tab: WorkspaceTab
}

final class SessionStore {
  private(set) var workspaces: [Workspace]
  private(set) var screen: ScreenState
  private(set) var home: Home?
  var activeWorkspace: Int {
    workspaces.firstIndex { $0.id == screen.activeWorkspaceId } ?? 0
  }
  var current: Workspace { workspaces[activeWorkspace] }

  init(
    workspaces: [Workspace] = [], activeWorkspace: Int = 0,
    selections: [UUID: ScreenState.Selection] = [:]
  ) {
    self.workspaces = []
    screen = ScreenState()
    load(workspaces: workspaces, activeWorkspace: activeWorkspace, selections: selections)
  }

  func load(
    workspaces: [Workspace], activeWorkspace: Int,
    selections: [UUID: ScreenState.Selection] = [:], home: Home? = nil
  ) {
    self.workspaces = workspaces
    screen = ScreenState(
      activeWorkspaceId: workspaces.indices.contains(activeWorkspace)
        ? workspaces[activeWorkspace].id : nil,
      selections: selections, windowSize: screen.windowSize)
    self.home = home.flatMap { home in
      workspaces.contains { $0.id == home.workspaceId } ? home : nil
    }
    for ws in workspaces {
      ws.tabs = Self.grouped(ws.tabs)
      settle(ws)
    }
  }

  private func settle(_ ws: Workspace) {
    if isValid(screen.selection(of: ws), in: ws) { return }
    screen.select(restingSelection(of: ws), in: ws)
  }

  private func isValid(_ selection: ScreenState.Selection, in ws: Workspace) -> Bool {
    switch selection {
    case .tab(let tab): return allTabs(in: ws).contains { $0 === tab }
    case .empty: return allTabs(in: ws).isEmpty
    }
  }

  private func restingSelection(of ws: Workspace) -> ScreenState.Selection {
    allTabs(in: ws).first.map { .tab($0) } ?? .empty
  }

  func ensureHome(rootPath: String, makeTab: (Workspace) -> WorkspaceTab) {
    if let i = homeIndex {
      workspaces[i].rootPath = rootPath
      return
    }
    let ws = Workspace(name: "Home", rootPath: rootPath)
    workspaces.append(ws)
    home = Home(workspaceId: ws.id, tab: makeTab(ws))
    settle(ws)
  }

  func replaceHomeTab(with tab: WorkspaceTab) {
    guard let home, let index = homeIndex else { return }
    _ = insert(home.tab, intoWorkspaceAt: index)
    self.home = Home(workspaceId: home.workspaceId, tab: tab)
  }

  private func tabCwd(inWorkspaceAt i: Int) -> String? {
    screen.selectedTab(in: workspaces[i])?.cwd
  }

  static var defaultNewWorkspaceRoot: String {
    FileManager.default.homeDirectoryForCurrentUser.path
  }

  func workspaceIndex(of tab: WorkspaceTab) -> Int? {
    workspaces.firstIndex { ws in allTabs(in: ws).contains { $0 === tab } }
  }

  var presentSessionIds: Set<String> {
    Set(allTabs().compactMap { $0.tab.terminalBody?.agentSlot.session?.sessionId })
  }

  var terminalConversations: Set<SessionEvent.Agent> {
    Set(allTabs().compactMap { $0.tab.terminalBody?.agentSlot.identity })
  }

  func baseDirectory(inWorkspaceAt i: Int) -> String {
    tabCwd(inWorkspaceAt: i) ?? workspaces[i].rootPath
  }

  @discardableResult func recordMaterialization(of tab: WorkspaceTab, in workspace: Workspace)
    -> Bool
  {
    guard workspaces.contains(where: { $0 === workspace }),
      allTabs(in: workspace).contains(where: { $0 === tab })
    else { return false }
    tab.recordMaterializationStarted()
    return true
  }

  @discardableResult func recordWorkspaceUse(_ workspace: Workspace) -> Bool {
    guard workspaces.contains(where: { $0 === workspace }) else { return false }
    workspace.lastUsedAt = Date()
    return true
  }

  @discardableResult func recordSelection(
    _ selection: ScreenState.Selection, inWorkspaceAt index: Int, inEditor: Bool = false
  ) -> Bool {
    guard workspaces.indices.contains(index) else { return false }
    let ws = workspaces[index]
    guard isValid(selection, in: ws) else { return false }
    if selection != .empty { recordWorkspaceUse(ws) }
    screen.activate(ws)
    screen.select(selection, in: ws)
    screen.setShowsEditor(inEditor)
    return true
  }

  func setShowsEditor(_ shows: Bool) { screen.setShowsEditor(shows) }

  func setWindowSize(_ size: WindowSize?) { screen.windowSize = size }

  func nextSelection() -> ScreenState.Selection? { cycledSelection(by: 1) }

  func prevSelection() -> ScreenState.Selection? { cycledSelection(by: -1) }

  private func cycledSelection(by step: Int) -> ScreenState.Selection? {
    let ws = current
    let ring = allTabs(in: ws).map { ScreenState.Selection.tab($0) }
    guard let i = ring.firstIndex(of: screen.selection(of: ws)) else { return nil }
    return ring[(i + step + ring.count) % ring.count]
  }

  @discardableResult func insertTab(_ tab: WorkspaceTab, intoWorkspaceAt i: Int) -> Int {
    let dest = insert(tab, intoWorkspaceAt: i)
    if i != activeWorkspace { screen.select(.tab(tab), in: workspaces[i]) }
    return dest
  }

  func insertTabUnselected(_ tab: WorkspaceTab, intoWorkspaceAt i: Int) -> Int {
    let dest = insert(tab, intoWorkspaceAt: i)
    let ws = workspaces[i]
    if screen.selection(of: ws) == .empty { screen.select(.tab(tab), in: ws) }
    return dest
  }

  private func insert(_ tab: WorkspaceTab, intoWorkspaceAt i: Int) -> Int {
    let ws = workspaces[i]
    let dest = Self.insertionIndex(forKey: tab.segmentKey, in: ws.tabs)
    ws.tabs.insert(tab, at: dest)
    return dest
  }

  @discardableResult func moveTab(from: Int, to: Int) -> Bool {
    let tabs = current.tabs
    guard tabs.indices.contains(from), (0...tabs.count).contains(to) else { return false }
    let r = Self.segment(containing: from, in: tabs)
    guard (r.lowerBound...r.upperBound).contains(to) else { return false }
    let dest = to > from ? to - 1 : to
    guard dest != from else { return false }
    let ws = current
    let moved = ws.tabs.remove(at: from)
    ws.tabs.insert(moved, at: dest)
    return true
  }

  private func detach(_ tab: WorkspaceTab, origin: TabCloseOrigin) {
    tab.recordDetached(origin: origin)
  }

  enum CloseTabOutcome {
    case notFound
    case activeSelectionChanged
    case activeSelectionUnchanged
  }

  func removeTab(_ tab: WorkspaceTab, origin: TabCloseOrigin) -> CloseTabOutcome {
    guard
      let wsIndex = workspaces.firstIndex(where: { ws in ws.tabs.contains { $0 === tab } })
    else { return .notFound }
    let ws = workspaces[wsIndex]
    guard let idx = ws.tabs.firstIndex(where: { $0 === tab }) else { return .notFound }

    detach(tab, origin: origin)
    let wasSelected = screen.selectedTab(in: ws) === tab
    let r = Self.segment(containing: idx, in: ws.tabs)
    ws.tabs.remove(at: idx)
    if wasSelected {
      let next =
        idx == r.upperBound - 1 && r.lowerBound < idx ? idx - 1 : min(idx, ws.tabs.count - 1)
      screen.select(
        ws.tabs.indices.contains(next) ? .tab(ws.tabs[next]) : restingSelection(of: ws), in: ws)
    }
    return wasSelected && wsIndex == activeWorkspace
      ? .activeSelectionChanged : .activeSelectionUnchanged
  }

  private func mruWorkspaceIndex(excluding index: Int) -> Int? {
    workspaces.indices.filter { $0 != index }.max {
      (workspaces[$0].lastUsedAt ?? .distantPast) < (workspaces[$1].lastUsedAt ?? .distantPast)
    }
  }

  @discardableResult func setActiveWorkspace(_ index: Int) -> Bool {
    guard workspaces.indices.contains(index), index != activeWorkspace else { return false }
    screen.activate(workspaces[index])
    return true
  }

  func createWorkspace(name: String, rootPath: String) {
    let index = appendWorkspace(name: name, rootPath: rootPath)
    screen.activate(workspaces[index])
  }

  func appendWorkspace(name: String, rootPath: String) -> Int {
    workspaces.append(Workspace(name: name, rootPath: (rootPath as NSString).expandingTildeInPath))
    return workspaces.count - 1
  }

  @discardableResult func renameWorkspace(_ index: Int, to name: String) -> Bool {
    let trimmed = name.trimmingCharacters(in: .whitespaces)
    guard workspaces.indices.contains(index), !trimmed.isEmpty else { return false }
    workspaces[index].name = trimmed
    return true
  }

  @discardableResult func setWorkspaceDir(_ index: Int, to path: String) -> Bool {
    guard workspaces.indices.contains(index), canChangeDir(index), !path.isEmpty else {
      return false
    }
    workspaces[index].rootPath = (path as NSString).expandingTildeInPath
    return true
  }

  enum CloseWorkspaceOutcome {
    case invalid
    case activeChanged(selectedTab: WorkspaceTab?)
    case backgroundChanged(selectedTab: WorkspaceTab?)
  }

  func closeWorkspace(_ index: Int, origin: TabCloseOrigin) -> CloseWorkspaceOutcome {
    guard workspaces.indices.contains(index), removalBlocker(index) == nil else { return .invalid }
    let ws = workspaces[index]
    let selectedTab = screen.selectedTab(in: ws)
    let target =
      index == activeWorkspace ? mruWorkspaceIndex(excluding: index).map { workspaces[$0] } : nil
    ws.tabs.forEach { detach($0, origin: origin) }
    workspaces.remove(at: index)
    screen.forget(ws)
    guard let target else { return .backgroundChanged(selectedTab: selectedTab) }
    screen.activate(target)
    return .activeChanged(selectedTab: selectedTab)
  }
}
