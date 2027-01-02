import Foundation
import OrbeRemoteWire

extension MacLink {
  private struct ScreenText: Decodable {
    let text: String
  }

  public func content(of requestId: String) async throws(RequestFailure) -> RemoteRequestContent {
    try await request(.getRequest, ["requestId": requestId])
  }

  public func answer(
    _ answer: RemoteRequestAnswer, by deadline: ContinuousClock.Instant
  ) async throws(RequestFailure) -> RemoteAnswerOutcome {
    try await request(.answerRequest, answer, by: deadline)
  }

  public func conversation(of tabId: Int) async throws(RequestFailure) -> RemoteConversation {
    try await request(.readConversation, ["tabId": tabId])
  }

  public func screenText(of tabId: Int) async throws(RequestFailure) -> String {
    let reply: ScreenText = try await request(.getTabText, ["tabId": tabId])
    return reply.text
  }

  public func instruct(
    _ request: SendInstructionRequest, by deadline: ContinuousClock.Instant
  ) async throws(RequestFailure) -> SendInstructionReply {
    try await self.request(.sendInstruction, request, by: deadline)
  }

  public func cancelInstruction(
    _ request: CancelInstructionRequest, by deadline: ContinuousClock.Instant
  ) async throws(RequestFailure) -> CancelInstructionReply {
    try await self.request(.cancelInstruction, request, by: deadline)
  }

  public func markRead(_ request: MarkReadRequest) async throws(RequestFailure) -> MarkReadReply {
    try await self.request(.markRead, request)
  }

  public func startOptions(in workspaceId: UUID) async throws(RequestFailure) -> StartOptions {
    try await request(.listStartOptions, StartOptionsRequest(workspaceId: workspaceId))
  }

  public func startSources(
    in workspaceId: UUID, refresh: Bool
  ) async throws(RequestFailure) -> StartSources {
    try await request(
      .listStartSources, StartSourcesRequest(workspaceId: workspaceId, refresh: refresh))
  }

  public func start(
    _ request: StartConversationRequest, by deadline: ContinuousClock.Instant
  ) async throws(RequestFailure) -> StartConversationReply {
    try await self.request(.startConversation, request, by: deadline)
  }

  public func startContent(of startId: UUID) async throws(RequestFailure) -> StartContent {
    try await request(.getStart, StartRequest(startId: startId))
  }

  public func cancelStart(
    _ request: CancelStartRequest, by deadline: ContinuousClock.Instant
  ) async throws(RequestFailure) -> CancelStartReply {
    try await self.request(.cancelStart, request, by: deadline)
  }

  public func dismissStart(
    _ startId: UUID, by deadline: ContinuousClock.Instant
  ) async throws(RequestFailure) -> DismissStartReply {
    try await request(.dismissStart, StartRequest(startId: startId), by: deadline)
  }
}
