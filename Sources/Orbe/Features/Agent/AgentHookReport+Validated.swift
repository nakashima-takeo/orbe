import OrbeSessionLog
import OrbeTerminalWire

extension AgentHookReport {
  private static let states: Set = ["idle", "working", "waiting", "done", clearedState]
  private static let messageSources: Set = ["tool", "notification"]
  private static let agentLimit = 64

  // report.sock には、orbe-report 以外のプログラムも書ける。
  var validated: AgentHookReport? {
    guard Self.states.contains(state), hasValidAgent, hasValidSessionId else { return nil }
    var report = self
    report.message = message.flatMap(AgentReportText.sanitized)
    report.messageSource = messageSource.flatMap { Self.messageSources.contains($0) ? $0 : nil }
    report.reason = reason.flatMap(AgentReportText.sanitized)
    return report
  }

  private var hasValidAgent: Bool {
    !agent.isEmpty && agent.utf8.count <= Self.agentLimit
      && agent.unicodeScalars.allSatisfy { $0.properties.generalCategory != .control }
  }

  // 再開のコマンドに入る。
  private var hasValidSessionId: Bool {
    sessionId.map(AgentSessionId.isSafe) ?? true
  }
}
