import AppKit

extension WorkspaceTab {
  var agentStateKind: AgentStateIcon.Kind? { AgentStateIcon.tabKind(state: agentState) }

  func consumeDoneState() {
    switch body {
    case .terminal(let b):
      b.consumeDoneState()
    case .harness(let b):
      MainActor.assumeIsolated { b.consumeDoneState() }
    }
  }

  func resetAgentState() {
    terminalBody?.resetAgentState()
  }
}
