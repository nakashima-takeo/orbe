import Foundation

extension SessionStore {
  struct Home {
    let workspaceId: UUID
    let tab: WorkspaceTab
  }

  var homeIndex: Int? {
    guard let home else { return nil }
    return workspaces.firstIndex { $0.id == home.workspaceId }
  }

  func isHome(_ index: Int) -> Bool { index == homeIndex }

  var originWorkspaceIndex: Int? { workspaces.indices.first { !isHome($0) } }

  func isHomeTab(_ tab: WorkspaceTab) -> Bool { home?.tab === tab }

  var isHomeTabSelected: Bool {
    guard let home, let homeIndex else { return false }
    return screen.selectedTab(in: workspaces[homeIndex]) === home.tab
  }

  func allTabs(in ws: Workspace) -> [WorkspaceTab] {
    guard let home, home.workspaceId == ws.id else { return ws.tabs }
    return [home.tab] + ws.tabs
  }

  func allTabs() -> [TabRef] {
    workspaces.enumerated().flatMap { wi, ws in
      allTabs(in: ws).map { TabRef(workspaceIndex: wi, tab: $0) }
    }
  }

  func listedTabs() -> [TabRef] {
    workspaces.enumerated().flatMap { wi, ws in
      ws.tabs.map { TabRef(workspaceIndex: wi, tab: $0) }
    }
  }

  func listedTab(id: Int) -> WorkspaceTab? {
    listedTabs().first { $0.tab.id == id }?.tab
  }

  func groups(in ws: Workspace) -> [TabGroup] {
    var seen = Set<ObjectIdentifier>()
    return allTabs(in: ws).compactMap {
      seen.insert(ObjectIdentifier($0.group)).inserted ? $0.group : nil
    }
  }

  enum RemovalBlocker {
    case home
    case lastRegularWorkspace
  }

  func removalBlocker(_ index: Int) -> RemovalBlocker? {
    if isHome(index) { return .home }
    let regularCount = workspaces.count - (homeIndex == nil ? 0 : 1)
    return regularCount <= 1 ? .lastRegularWorkspace : nil
  }

  func canChangeDir(_ index: Int) -> Bool { !isHome(index) }

  func canClose(_ tab: WorkspaceTab) -> Bool { !isHomeTab(tab) }
}
