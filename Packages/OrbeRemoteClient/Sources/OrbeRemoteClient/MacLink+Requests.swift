import Foundation
import OrbeRemoteWire

extension MacLink {
  public func content(of requestId: String) async throws(RequestFailure) -> RemoteRequestContent {
    fatalError("unimplemented")
  }

  public func answer(
    _ answer: RemoteRequestAnswer
  ) async throws(RequestFailure) -> RemoteAnswerOutcome {
    fatalError("unimplemented")
  }

  public func conversation(of tabId: Int) async throws(RequestFailure) -> RemoteConversation {
    fatalError("unimplemented")
  }

  public func screenText(of tabId: Int) async throws(RequestFailure) -> String {
    fatalError("unimplemented")
  }

  public func instruct(
    _ request: SendInstructionRequest
  ) async throws(RequestFailure) -> SendInstructionReply {
    fatalError("unimplemented")
  }

  public func markRead(_ request: MarkReadRequest) async throws(RequestFailure) -> MarkReadReply {
    fatalError("unimplemented")
  }

  public func startOptions(in workspaceId: UUID) async throws(RequestFailure) -> StartOptions {
    fatalError("unimplemented")
  }

  public func start(
    _ request: StartConversationRequest
  ) async throws(RequestFailure) -> StartConversationReply {
    fatalError("unimplemented")
  }
}
