import Foundation

extension TerminalTabBody {
  /// 端末会話へ今、文字を貼って Enter してよいか（解けた待ちの続きから）。
  var acceptsConversationInput: Bool {
    guard !isDormant, let report = agentReport, report.state == "idle" || report.state == "done",
      let group = report.foregroundGroup, surface.foregroundProcessGroup == group
    else { return false }
    return ProcessGroup.isRunning(group)
  }

  /// 今の端末の前面のプロセスグループで、報告者がそこに属するもの。属さなければ nil。
  func foreground(reportedBy report: AgentHookReport) -> pid_t? {
    surface.foregroundProcessGroup.flatMap { $0 == report.reporterGroup ? $0 : nil }
  }
}
