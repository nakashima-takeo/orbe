import AppKit

extension WorkspaceTab {
  var agentStateKind: AgentStateIcon.Kind? { AgentStateIcon.tabKind(state: agentState) }

  func consumeDoneState() {
    switch body {
    case .terminal(let b):
      b.settleReport { $0 == "done" }
    case .harness(let b):
      MainActor.assumeIsolated { b.consumeDoneState() }
    }
  }

  func resetAgentState() {
    terminalBody?.settleReport { AgentRollup.priorityOrder.contains($0) }
  }
}
