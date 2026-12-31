import Foundation
import OrbeRemoteWire

extension SessionController {
  @MainActor
  var openRequests: [OpenRequest] {
    let tabs = store.listedTabs().map(\.tab)
    let inTabs = tabs.flatMap { harnessRequests(in: $0) }
    let inJobs = (conversationsHeldByJobs?() ?? []).flatMap { held in
      held.hub.inquiries.map { OpenRequest($0, in: held.hub, owner: .job(held.outermostRun)) }
    }
    let inTerminals = tabs.flatMap { terminalRequests(in: $0) }
    return inTabs + inJobs + inTerminals
  }

  @MainActor
  private func harnessRequests(in tab: WorkspaceTab) -> [OpenRequest] {
    guard case .live(let hub)? = tab.harnessBody?.binding, hub.owner == .tab else { return [] }
    return hub.inquiries.map { OpenRequest($0, in: hub, owner: .tab(tab.id)) }
  }

  @MainActor
  func inquiriesDidChange(_ change: HarnessInquiryQueue.Change) {
    if case .ended(let ids, let ending) = change { requestEndings.record(ids, ending) }
    ControlServer.shared.remoteStateDidChange()
  }

  func controlRequest(id: String) -> Result<RemoteRequestContent, ControlError> {
    MainActor.assumeIsolated {
      guard let request = openRequests.first(where: { $0.id == id }) else {
        return .failure(ControlError(code: -32004, message: "request not found"))
      }
      guard let content = request.content(localization: localization) else {
        return .failure(ControlError(code: -32000, message: "request has no content"))
      }
      return .success(content)
    }
  }

  func controlAnswerRequest(
    _ answer: RemoteRequestAnswer, from deviceKey: Data
  ) -> Result<RemoteAnswerOutcome, ControlError> {
    MainActor.assumeIsolated {
      Result { () throws(ControlError) in
        try deliver(RequestEndings.AcceptedAnswer(deviceKey: deviceKey, answer: answer))
      }
    }
  }

  @MainActor
  private func deliver(
    _ answer: RequestEndings.AcceptedAnswer
  ) throws(ControlError) -> RemoteAnswerOutcome {
    if let outcome = requestEndings.outcome(of: answer) { return outcome }
    guard let request = openRequests.first(where: { $0.id == answer.answer.requestId }) else {
      return .notDelivered(.notFound)
    }
    guard request.isAnswerable else { return .notDelivered(.macOnly) }
    let decision = try request.decision(for: answer.answer)
    switch request.source {
    case .harness(let inquiry, let hub):
      try deliver(decision, to: inquiry, in: hub)
      requestEndings.accept(answer)
    case .raised(let raised, let content?):
      guard let output = content.output(for: decision) else {
        throw ControlError(code: -32000, message: "cannot answer the request")
      }
      requestHooks.removeValue(forKey: raised.id)?.resume(.output(output))
      requestEndings.accept(answer)
      terminal(raising: raised.id)?.endRequest(raised.id, .answered)
    case .raised(_, nil), .terminal: return .notDelivered(.macOnly)
    }
    return .accepted
  }

  @MainActor
  private func deliver(
    _ decision: OpenRequest.Decision, to inquiry: HarnessInquiry, in hub: HarnessHub
  ) throws(ControlError) {
    let answer: HarnessInquiryAnswer
    switch decision {
    case .choice(.interrupt, _):
      let undelivered = hub.interrupt()
      if !undelivered.isEmpty { hub.notify(.recoveredInput(undelivered)) }
      return
    case .choice(.cli(let option), _): answer = .permission(optionId: option.optionId)
    case .answers(let texts): answer = .question(answers: texts)
    case .choice(.claude, _): throw ControlError(code: -32602, message: "invalid optionId")
    }
    do { try hub.answer(inquiryId: inquiry.id, with: answer) } catch {
      throw ControlError(
        code: -32000, message: "cannot answer the request: \(error.localizedDescription)")
    }
  }
}
