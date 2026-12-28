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
  private(set) var activeWorkspace: Int
  private(set) var home: Home?
  var current: Workspace { workspaces[activeWorkspace] }

  init(workspaces: [Workspace] = [], activeWorkspace: Int = 0) {
    self.workspaces = workspaces
    self.activeWorkspace = activeWorkspace
  }

  func load(workspaces: [Workspace], activeWorkspace: Int, home: Home? = nil) {
    self.workspaces = workspaces
    self.activeWorkspace = activeWorkspace
    self.home = home.flatMap { home in
      workspaces.contains { $0.id == home.workspaceId } ? home : nil
    }
    for ws in workspaces {
      ws.tabs = Self.grouped(ws.tabs)
      settle(ws)
    }
  }

  private func settle(_ ws: Workspace) {
    if isValid(ws.selection, in: ws) { return }
    ws.selection = restingSelection(of: ws)
  }

  private func isValid(_ selection: Workspace.Selection, in ws: Workspace) -> Bool {
    switch selection {
    case .tab(let tab): return allTabs(in: ws).contains { $0 === tab }
    case .empty: return allTabs(in: ws).isEmpty
    }
  }

  private func restingSelection(of ws: Workspace) -> Workspace.Selection {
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
    workspaces[i].selectedTab?.cwd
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
    _ selection: Workspace.Selection, inWorkspaceAt index: Int
  ) -> Bool {
    guard workspaces.indices.contains(index) else { return false }
    let ws = workspaces[index]
    guard isValid(selection, in: ws) else { return false }
    activeWorkspace = index
    if selection != .empty { recordWorkspaceUse(ws) }
    ws.selection = selection
    return true
  }

  func nextSelection() -> Workspace.Selection? { cycledSelection(by: 1) }

  func prevSelection() -> Workspace.Selection? { cycledSelection(by: -1) }

  private func cycledSelection(by step: Int) -> Workspace.Selection? {
    let ws = current
    let ring = allTabs(in: ws).map { Workspace.Selection.tab($0) }
    guard let i = ring.firstIndex(of: ws.selection) else { return nil }
    return ring[(i + step + ring.count) % ring.count]
  }

  @discardableResult func insertTab(_ tab: WorkspaceTab, intoWorkspaceAt i: Int) -> Int {
    let dest = insert(tab, intoWorkspaceAt: i)
    if i != activeWorkspace { workspaces[i].selection = .tab(tab) }
    return dest
  }

  func insertTabUnselected(_ tab: WorkspaceTab, intoWorkspaceAt i: Int) -> Int {
    let dest = insert(tab, intoWorkspaceAt: i)
    if workspaces[i].selection == .empty { workspaces[i].selection = .tab(tab) }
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
    let wasSelected = ws.selectedTab === tab
    let r = Self.segment(containing: idx, in: ws.tabs)
    ws.tabs.remove(at: idx)
    if wasSelected {
      let next =
        idx == r.upperBound - 1 && r.lowerBound < idx ? idx - 1 : min(idx, ws.tabs.count - 1)
      ws.selection = ws.tabs.indices.contains(next) ? .tab(ws.tabs[next]) : restingSelection(of: ws)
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
    activeWorkspace = index
    return true
  }

  func createWorkspace(name: String, rootPath: String) {
    activeWorkspace = appendWorkspace(name: name, rootPath: rootPath)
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
    case activeChanged
    case backgroundChanged
  }

  func closeWorkspace(_ index: Int, origin: TabCloseOrigin) -> CloseWorkspaceOutcome {
    guard workspaces.indices.contains(index), removalBlocker(index) == nil else { return .invalid }
    guard index == activeWorkspace else {
      workspaces[index].tabs.forEach { detach($0, origin: origin) }
      workspaces.remove(at: index)
      if index < activeWorkspace { activeWorkspace -= 1 }
      return .backgroundChanged
    }
    guard let target = mruWorkspaceIndex(excluding: index) else { return .invalid }
    let targetWS = workspaces[target]
    workspaces[index].tabs.forEach { detach($0, origin: origin) }
    workspaces.remove(at: index)
    activeWorkspace = workspaces.firstIndex { $0 === targetWS } ?? 0
    return .activeChanged
  }
}
