import Foundation
import OrbeRemoteClient
import OrbeRemoteWire

extension RemoteMacs {
  func start(
    in workspace: WorkspaceRef, from source: WorktreeSource.ID?, agent: StartOption.ID,
    prompt: String, attempt: UUID
  ) async throws(Failure) -> StartResult {
    let start = StartRef(mac: workspace.mac, id: attempt)
    let link = link(workspace.mac)
    let request = StartConversationRequest(
      workspaceId: workspace.id, agent: agent, prompt: prompt, requestId: attempt, source: source)
    let reply: StartConversationReply
    do throws(Failure) {
      reply = try await deliver(
        attempt, to: workspace.mac, until: { [weak self] in self?.lists(start) ?? true },
        { link throws(RequestFailure) in try await link.start(request) })
    } catch .noResponse {
      await wait(upTo: nil) { [weak self] in
        guard let self else { return true }
        return lists(start) || self.link(start.mac) !== link || link?.status == .connected
      }
      if lists(start) { return .received }
      throw self.link(start.mac) === link ? .unlisted : .unconfirmed
    }
    let tab = reply.tabId.map { TabRef(mac: workspace.mac, id: $0) }
    if let tab, [.started, .notStarted].contains(reply.outcome) {
      await wait { [weak self] in self?.row(of: tab) != nil }
    }
    if lists(start) { return .received }
    switch (reply.outcome, tab) {
    case (.started, let tab?): return .opened(tab, .started)
    case (.notStarted, let tab?):
      return .opened(tab, .notStarted(message: reply.message, at: reply.stateChangedAt?.date))
    case (.failed, _): throw Failure(reason: reply.message)
    case (.unknown, _), (_, nil): throw .unconfirmed
    }
  }

  func cancel(_ start: StartRef) async throws(Failure) -> CancelResult {
    let request = CancelStartRequest(startId: start.id, requestId: UUID())
    let reply = try await deliver(
      request.requestId, to: start.mac,
      { link throws(RequestFailure) in try await link.cancelStart(request) })
    return reply.outcome == .cancelled ? .cancelled : .notCancelled
  }

  func dismiss(_ start: StartRef) async throws(Failure) {
    _ = try await deliver(UUID(), to: start.mac) { link throws(RequestFailure) in
      try await link.dismissStart(start.id)
    }
  }

  private func lists(_ start: StartRef) -> Bool { all.conversation(startedAs: start) != nil }
}
