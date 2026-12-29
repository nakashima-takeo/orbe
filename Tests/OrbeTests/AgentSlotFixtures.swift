import Foundation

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

extension WindowController {
  func controlReportAgent(tab: WorkspaceTab, report: AgentHookReport) {
    guard let terminal = tab.terminalBody else {
      preconditionFailure("controlReportAgent shortcut requires a terminal tab")
    }
    controlReportAgent(tab: tab, terminal: terminal, report: report)
  }
}
