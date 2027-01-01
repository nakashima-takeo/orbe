import Foundation

enum TabEvent {
  case agentState(TabAgentStatus?, sessionId: String?)
  case agentChanged
  case needsAttention
  // 完了したエージェントが、次の指示を受け取れるかもしれない。
  case awaitsInstruction
  case hookReported
  case exchangesReported([ExchangeReport])
  case requestsEnded([RaisedRequests.Ended])
  case titleChanged
  case pwd(String)
  case identity(WorkspaceTab.IdentityTransition, at: Date)
  case closeRequested
  case terminalStatusChanged
  case cwdSynced
  case connectionChanged

  var isAboutAgent: Bool {
    switch self {
    case .agentState, .agentChanged, .needsAttention, .awaitsInstruction, .hookReported,
      .exchangesReported, .requestsEnded:
      true
    case .titleChanged, .pwd, .identity, .closeRequested, .terminalStatusChanged, .cwdSynced,
      .connectionChanged:
      false
    }
  }
}
