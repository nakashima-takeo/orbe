import AppKit

/// タブのエージェント状態の読み（タブグリフ向け）と、`idle` への書き戻しの入口。
extension WorkspaceTab {
  /// タブグリフに出す状態種別（規則は `AgentStateIcon.tabKind`）。
  var agentStateKind: AgentStateIcon.Kind? { AgentStateIcon.tabKind(state: agentState) }

  /// タブ活性化＝完了通知の消費。`done` を `idle` に遷移させる。
  func consumeDoneState() {
    switch body {
    case .terminal(let b):
      b.settleReport { $0 == "done" }
    case .harness(let b):
      MainActor.assumeIsolated { b.consumeDoneState() }
    }
  }

  /// ユーザー操作（タブのコンテキストメニュー）によるリセット。waiting / working / done を `idle` へ遷移させる。
  func resetAgentState() {
    terminalBody?.settleReport { AgentRollup.priorityOrder.contains($0) }
  }
}
