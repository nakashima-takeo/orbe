import Foundation

@testable import Orbe

/// タブへ「稼働中の自己報告」を 1 発で立てるテスト用ヘルパ。production の報告経路（`applyReport`）を
/// そのまま通す——slot の外部代入は無いので、テストも同じ 1 経路で立てる。同一性はテストが読まない
/// 限りダミーで良い。
func setReportedState(
  _ tab: WorkspaceTab, _ state: String, at date: Date = Date(),
  message: AgentMessage? = nil, command: String = "claude", sessionId: String? = nil
) {
  tab.terminalBody?.applyReport(
    AgentHookReport(agent: command, state: state, sessionId: sessionId, message: message),
    now: date)
}

/// タブの端末の前面のプロセスを報告者としたときの、報告者のグループ（`report_agent` の接続が取るものと同じ辿り方）。
/// 本物の報告は前面の agent の hook から来る。
func foregroundReporter(_ tab: WorkspaceTab) -> pid_t? {
  tab.surface?.foregroundProcessGroup.flatMap(ProcessGroup.terminalGroup)
}

/// タブのエージェントを終わらせる（hook の `clear` 報告と同じ経路。`.none` なら no-op）。
func clearAgentState(_ tab: WorkspaceTab) {
  tab.terminalBody?.applyReport(AgentHookReport(agent: "claude", state: "clear"))
}

/// 報告前の稼働（`.live(session, report: nil)`）を持つタブ。production でこの形が生まれる唯一の経路
/// ＝休眠チケットの起床（resume が解けた直後・最初の hook 報告前）を踏む。
func liveUnreportedTab(session: AgentSession, cwd: String = "/tmp") -> WorkspaceTab {
  let tab = WorkspaceTab.alone(
    restoring: TabState(cwd: cwd, agent: session, explicitTitle: nil),
    resumeSpawn: { session, _ in ("\(session.command) --resume \(session.sessionId ?? "")", [:])
    })
  tab.recordMaterializationStarted()
  return tab
}

extension WindowController {
  /// 端末タブ前提の既存テスト用ショートカット。本番の `ControlTarget` 契約は `terminal: TerminalTabBody` 必須。
  func controlReportAgent(tab: WorkspaceTab, report: AgentHookReport) {
    guard let terminal = tab.terminalBody else {
      preconditionFailure("controlReportAgent shortcut requires a terminal tab")
    }
    controlReportAgent(tab: tab, terminal: terminal, report: report)
  }
}
