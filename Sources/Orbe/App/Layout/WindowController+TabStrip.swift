import AppKit

extension WindowController {
  func tabStrip(of ws: Workspace) -> TabStrip {
    TabStrip(
      segments: SessionStore.segments(of: ws.tabs).map { r in
        let key = ws.tabs[r.lowerBound].segmentKey
        return TabStrip.Segment(
          cells: r.map { i in
            let tab = ws.tabs[i]
            let glyph = tab.activated ? tab.agentStateKind : nil
            return TabStrip.Cell(
              index: i, title: tab.displayTitle(workspaceRoot: ws.rootPath),
              glyph: glyph, tabId: tab.id,
              canResetAgentState: tab.isTerminal && glyph != nil,
              queuedInstructions: session.queuedInstructions(of: tab))
          },
          colorIndex: WorktreeColor.index(forKey: key.groupKey),
          name: Self.segmentName(key: key.groupKey), isJob: key.isJobTab)
      })
  }

  static func segmentName(key: String) -> String {
    GitWorktreeRoot.branch(at: key) ?? (key as NSString).lastPathComponent
  }

  func chromeSelection(of ws: Workspace) -> StatusRowModel.Selection {
    switch store.screen.selection(of: ws) {
    case .empty: return .empty
    case .tab(let tab):
      return store.isHomeTab(tab)
        ? .home : store.screen.selectedTabIndex(in: ws).map { .tab($0) } ?? .empty
    }
  }
}
