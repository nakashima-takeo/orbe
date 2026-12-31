import Foundation
import OrbeTerminalCore
import OrbeTerminalWire

@testable import Orbe

func setReportedState(
  _ tab: WorkspaceTab, _ state: String, at date: Date = Date(),
  message: AgentMessage? = nil, command: String = "claude", sessionId: String? = nil
) {
  tab.terminalBody?.applyReport(
    AgentHookReport(agent: command, state: state, sessionId: sessionId, message: message),
    now: date)
}

func shownMessage(of tab: WorkspaceTab) -> String? {
  tab.agentStatus?.message?.resolve(with: LocalizationStore(language: .ja))
}

func clearAgentState(_ tab: WorkspaceTab) {
  tab.terminalBody?.applyReport(AgentHookReport(agent: "claude", state: "clear"))
}

func liveUnreportedTab(session: AgentSession, cwd: String = "/tmp") -> WorkspaceTab {
  let tab = WorkspaceTab.alone(
    restoring: TabState(cwd: cwd, agent: session, explicitTitle: nil),
    resumeSpawn: { session in ("\(session.command) --resume \(session.sessionId ?? "")", [:])
    })
  tab.recordMaterializationStarted()
  return tab
}

extension AgentHookReport {
  init(
    agent: String, state: String, sessionId: String? = nil, message: AgentMessage? = nil,
    reason: String? = nil, completion: Completion? = nil, turnId: String? = nil,
    prompt: String? = nil, response: String? = nil, questions: [Question]? = nil,
    toolName: String? = nil
  ) {
    self.init(
      terminal: TerminalID(1), shellId: nil, agent: agent, state: state, sessionId: sessionId,
      message: message?.text, messageSource: message?.source, reason: reason, reportedAt: nil,
      completion: completion, turnId: turnId, prompt: prompt.flatMap { Passage($0) },
      response: response.flatMap { Passage($0) }, questions: questions, toolName: toolName)
  }
}

extension AgentRequestReport {
  init(_ request: Request, agent: String = "claude") {
    self.init(terminal: TerminalID(1), shellId: nil, agent: agent, request: request)
  }
}

extension AgentRequestReport.Request {
  static func raised(
    _ id: String = UUID().uuidString, sessionId: String = "s-1", toolName: String = "Bash",
    subject: String? = nil, background: String? = nil, isInTmux: Bool = false,
    subagentId: String? = nil, at date: Date? = nil
  ) -> Self {
    Self(
      id: id, sessionId: sessionId, toolName: toolName, subject: subject,
      background: background.map { AgentRequestReport.Background(cwd: $0) }, isInTmux: isInTmux,
      subagentId: subagentId, raisedAt: date)
  }
}

extension TerminalTabBody {
  func applyReport(_ report: AgentHookReport, now: Date = Date()) {
    applyReports([.hook(report.bytes)], receivedAt: now)
  }

  func endTools(of subagentId: String, at endedAt: Date = Date(), now: Date = Date()) {
    let report = SubagentToolEndReport(
      terminal: TerminalID(1), shellId: nil, subagentId: subagentId, endedAt: endedAt)
    applyReports([.hook(report.bytes)], receivedAt: now)
  }

  func raise(_ request: AgentRequestReport.Request, now: Date = Date()) {
    applyReports([.hook(AgentRequestReport(request).bytes)], receivedAt: now)
  }

  func applyProgramStatus(_ status: ProgramStatus, now: Date = Date()) {
    applyReports([.programStatus(status, receivedAt: now)], receivedAt: now)
  }

  func applyCommandEnd(now: Date = Date()) {
    applyReports([.commandEnd(receivedAt: now)], receivedAt: now)
  }
}

extension WindowController {
  func deliverReport(tab: WorkspaceTab, report: AgentHookReport) {
    deliverReports([report], to: tab)
  }

  func deliverReports(_ reports: [AgentHookReport], to tab: WorkspaceTab) {
    deliverReports(reports.map { .hook($0.bytes) }, to: tab)
  }

  func deliverReports(_ reports: [TerminalReport], to tab: WorkspaceTab) {
    precondition(workspaces.contains { $0.tabs.contains { $0 === tab } }, "このウィンドウのタブではない")
    guard let onEvent = tab.terminalBody?.terminal.onEvent else {
      preconditionFailure("報告を届ける端末が、タブにつながっていない")
    }
    onEvent(.agentReports(reports))
  }
}
