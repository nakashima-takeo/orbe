import Foundation
import OrbeRemoteWire
import OrbeTerminalWire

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
        return .success(RemoteConversation(exchange, questions: []))
      }
      guard let slot = tab.terminalBody?.agentSlot, slot.session != nil else {
        return .failure(ControlError(code: -32000, message: "tab has no agent"))
      }
      let exchange = try slot.identity.flatMap(lastExchanges.exchange(of:)) ?? LastExchange()
      return .success(
        RemoteConversation(exchange, questions: slot.report?.pendingQuestions ?? []))
    } catch {
      return .failure(ControlError(code: -32000, message: "conversation unavailable: \(error)"))
    }
  }
}

extension RemoteConversation {
  fileprivate init(_ exchange: LastExchange, questions: [AgentHookReport.Question]) {
    self.init(
      prompt: exchange.prompt.map { Prompt(text: $0.text, truncated: $0.truncated) },
      response: exchange.response.map {
        Response(
          text: $0.text, truncated: $0.truncated, answersPrompt: exchange.relation == .answer)
      },
      questions: questions.isEmpty
        ? nil
        : questions.map {
          Question(question: $0.question, options: $0.options, multiSelect: $0.multiSelect)
        })
  }
}
