import Foundation

enum TabEvent {
  case agentState(TabAgentStatus?, sessionId: String?)
  case agentChanged
  case needsAttention
  case hookReported
  case exchangesReported([ExchangeReport])
  case titleChanged
  case pwd(String)
  case identity(WorkspaceTab.IdentityTransition, at: Date)
  case closeRequested
  case terminalStatusChanged
  case cwdSynced
  case connectionChanged

  var isAboutAgent: Bool {
    switch self {
    case .agentState, .agentChanged, .needsAttention, .hookReported, .exchangesReported: true
    case .titleChanged, .pwd, .identity, .closeRequested, .terminalStatusChanged, .cwdSynced,
      .connectionChanged:
      false
    }
  }
}
