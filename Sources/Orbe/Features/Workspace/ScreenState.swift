import Foundation

struct ScreenState {
  enum Selection: Equatable {
    case empty
    case tab(WorkspaceTab)

    static func == (a: Selection, b: Selection) -> Bool {
      switch (a, b) {
      case (.empty, .empty): return true
      case (.tab(let x), .tab(let y)): return x === y
      default: return false
      }
    }
  }

  private(set) var activeWorkspaceId: UUID?
  private var selections: [UUID: Selection]
  private(set) var showsEditor = false
  var windowSize: WindowSize?

  init(
    activeWorkspaceId: UUID? = nil, selections: [UUID: Selection] = [:],
    windowSize: WindowSize? = nil
  ) {
    self.activeWorkspaceId = activeWorkspaceId
    self.selections = selections
    self.windowSize = windowSize
  }

  func selection(of ws: Workspace) -> Selection { selections[ws.id] ?? .empty }

  func selectedTab(in ws: Workspace) -> WorkspaceTab? {
    if case .tab(let tab) = selection(of: ws) { return tab }
    return nil
  }

  func selectedTabIndex(in ws: Workspace) -> Int? {
    selectedTab(in: ws).flatMap { tab in ws.tabs.firstIndex { $0 === tab } }
  }

  mutating func activate(_ ws: Workspace) {
    guard ws.id != activeWorkspaceId else { return }
    activeWorkspaceId = ws.id
    showsEditor = false
  }

  mutating func select(_ selection: Selection, in ws: Workspace) {
    guard selection != self.selection(of: ws) else { return }
    selections[ws.id] = selection
    if ws.id == activeWorkspaceId { showsEditor = false }
  }

  mutating func setShowsEditor(_ shows: Bool) {
    guard let activeWorkspaceId, case .tab? = selections[activeWorkspaceId] else { return }
    showsEditor = shows
  }

  mutating func forget(_ ws: Workspace) { selections[ws.id] = nil }
}
