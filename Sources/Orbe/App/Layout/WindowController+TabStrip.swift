import AppKit

extension WindowController {
  /// タブ行の投影。連の分割は `SessionStore.segments(of:)`、色番号と名前は連の先頭タブのキーから。
  func tabStrip(of ws: Workspace) -> TabStrip {
    TabStrip(
      segments: SessionStore.segments(of: ws.tabs).map { r in
        let key = ws.tabs[r.lowerBound].groupKey
        return TabStrip.Segment(
          cells: r.map { i in
            let tab = ws.tabs[i]
            let glyph = tab.activated ? tab.agentStateKind : nil
            return TabStrip.Cell(
              index: i, title: tab.displayTitle(workspaceRoot: ws.rootPath),
              glyph: glyph, tabId: tab.id,
              canResetAgentState: tab.isTerminal && glyph != nil)
          },
          colorIndex: WorktreeColor.index(forKey: key), name: Self.segmentName(key: key))
      })
  }

  /// 連の名前。キー（worktree ルート）が checkout しているブランチ名で、detached HEAD・git の外ではフォルダ名。
  /// HEAD のファイルを同期で読むだけで、git コマンドは走らせない。
  static func segmentName(key: String) -> String {
    GitWorktreeRoot.branch(at: key) ?? (key as NSString).lastPathComponent
  }

  /// 選択の chrome への投影（並びのタブは位置で）。
  func chromeSelection(of ws: Workspace) -> StatusRowModel.Selection {
    switch ws.selection {
    case .empty: return .empty
    case .tab(let tab):
      return store.isHomeTab(tab) ? .home : ws.selectedTabIndex.map { .tab($0) } ?? .empty
    }
  }
}
