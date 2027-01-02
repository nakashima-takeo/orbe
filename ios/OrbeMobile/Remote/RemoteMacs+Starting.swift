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
      reply = try await send(request, as: start)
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
    let reply = try await send(
      request.requestId.uuidString, to: start.mac,
      { link, deadline throws(RequestFailure) in
        try await link.cancelStart(request, by: deadline)
      })
    return reply.outcome == .cancelled ? .cancelled : .notCancelled
  }

  func dismiss(_ start: StartRef) async throws(Failure) {
    _ = try await send(
      UUID().uuidString, to: start.mac,
      { link, deadline throws(RequestFailure) in
        try await link.dismissStart(start.id, by: deadline)
      })
  }

  private func send(
    _ request: StartConversationRequest, as start: StartRef
  ) async throws(Failure) -> StartConversationReply {
    let delivery = Task { () async -> Result<StartConversationReply, Failure> in
      do throws(Failure) {
        return .success(
          try await send(
            start.id.uuidString, to: start.mac,
            { link, deadline throws(RequestFailure) in
              try await link.start(request, by: deadline)
            }))
      } catch { return .failure(error) }
    }
    let arrival = Task {
      await wait(upTo: nil) { [weak self] in self?.lists(start) ?? true }
      delivery.cancel()
    }
    defer { arrival.cancel() }
    return try await delivery.value.get()
  }

  private func lists(_ start: StartRef) -> Bool { all.conversation(startedAs: start) != nil }
}
