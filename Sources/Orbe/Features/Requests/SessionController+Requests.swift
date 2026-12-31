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
    let inTerminals = tabs.compactMap { OpenRequest(terminal: $0, localization: localization) }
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
    guard request.isAnswerable, case .harness(let inquiry, let hub) = request.source else {
      return .notDelivered(.macOnly)
    }
    let decision = try OpenRequest.decision(
      for: answer.answer, to: inquiry, among: request.choices)
    switch decision {
    case .interrupt:
      let undelivered = hub.interrupt()
      if !undelivered.isEmpty { hub.notify(.recoveredInput(undelivered)) }
    case .answer(let harnessAnswer):
      do { try hub.answer(inquiryId: inquiry.id, with: harnessAnswer) } catch {
        throw ControlError(
          code: -32000, message: "cannot answer the request: \(error.localizedDescription)")
      }
    }
    requestEndings.accept(answer)
    return .accepted
  }
}
