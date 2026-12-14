import AppKit

extension WindowController {
  /// 全タブから worktree ごとの agent の索引を作り直す（`flushChrome` から）。載せるのは状態を報告している
  /// 稼働中の agent（端末・ハーネスの作業中・入力待ち・完了・休止）。
  func refreshWorktreeAgents() {
    worktreeAgents.update(
      store.allTabs().compactMap { ref in
        let tab = ref.tab
        guard let status = tab.agentStatus,
          let state = AgentStateIcon.kind(state: status.state),
          let name = worktreeAgentName(for: tab)
        else { return nil }
        let title = tab.displayTitle(workspaceRoot: workspaces[ref.workspaceIndex].rootPath)
        return (
          tab.groupKey,
          WorktreeAgentActivity.Agent(
            name: name, state: state, since: status.stateChangedAt, tabId: tab.id,
            tabTitle: title, branch: GitWorktreeRoot.branch(at: tab.groupKey),
            defaultBranch: GitWorktreeRoot.defaultBranch(at: tab.groupKey))
        )
      })
  }

  private func worktreeAgentName(for tab: WorkspaceTab) -> String? {
    switch tab.body {
    case .terminal(let terminal):
      return terminal.agentSlot.session?.command
    case .harness:
      guard tab.activated else { return nil }
      return localization.string(.harnessAgentName)
    }
  }
}
