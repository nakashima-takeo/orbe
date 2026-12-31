import Foundation
import OrbeRemoteWire

extension SessionController {
  func controlReadConversation(tabId: Int) -> Result<RemoteConversation, ControlError> {
    guard let tab = controlResolveTab(tabId) else {
      return .failure(ControlError(code: -32004, message: "tab not found"))
    }
    do {
      if let body = tab.harnessBody {
        let exchange = try MainActor.assumeIsolated {
          try harnessConversationStore.lastExchange(of: body.conversationId)
        }
        return .success(RemoteConversation(exchange))
      }
      guard let slot = tab.terminalBody?.agentSlot, slot.session != nil else {
        return .failure(ControlError(code: -32000, message: "tab has no agent"))
      }
      let exchange = try slot.identity.flatMap(lastExchanges.exchange(of:)) ?? LastExchange()
      return .success(RemoteConversation(exchange))
    } catch {
      return .failure(ControlError(code: -32000, message: "conversation unavailable: \(error)"))
    }
  }
}

extension RemoteConversation {
  fileprivate init(_ exchange: LastExchange) {
    self.init(
      prompt: exchange.prompt.map { Prompt(text: $0.text, truncated: $0.truncated) },
      response: exchange.response.map {
        Response(
          text: $0.text, truncated: $0.truncated, answersPrompt: exchange.relation == .answer)
      })
  }
}
