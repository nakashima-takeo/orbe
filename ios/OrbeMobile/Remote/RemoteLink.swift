import Foundation
import OrbeRemoteClient
import OrbeRemoteWire

@MainActor protocol RemoteLink: AnyObject, Sendable {
  var mac: RegisteredMac { get }
  var status: MacLink.Status { get }
  var state: RemoteState? { get }
  var snapshotID: UUID? { get }
  var clockOffset: TimeInterval { get }
  var canStartFromSources: Bool { get }
  var canQueueInstructions: Bool { get }
  var pushDestination: PushDestination? { get set }

  func resume()
  func suspend()
  func close()
  func unregister() async -> Bool

  func makeDeadline() -> ContinuousClock.Instant
  func content(of requestId: String) async throws(RequestFailure) -> RemoteRequestContent
  func answer(_ answer: RemoteRequestAnswer, by deadline: ContinuousClock.Instant)
    async throws(RequestFailure) -> RemoteAnswerOutcome
  func conversation(of tabId: Int) async throws(RequestFailure) -> RemoteConversation
  func screenText(of tabId: Int) async throws(RequestFailure) -> String
  func instruct(_ request: SendInstructionRequest, by deadline: ContinuousClock.Instant)
    async throws(RequestFailure) -> SendInstructionReply
  func cancelInstruction(
    _ request: CancelInstructionRequest, by deadline: ContinuousClock.Instant
  ) async throws(RequestFailure) -> CancelInstructionReply
  func markRead(_ request: MarkReadRequest) async throws(RequestFailure) -> MarkReadReply
  func startOptions(in workspaceId: UUID) async throws(RequestFailure) -> StartOptions
  func startSources(in workspaceId: UUID, refresh: Bool) async throws(RequestFailure)
    -> StartSources
  func start(_ request: StartConversationRequest, by deadline: ContinuousClock.Instant)
    async throws(RequestFailure) -> StartConversationReply
  func startContent(of startId: UUID) async throws(RequestFailure) -> StartContent
  func cancelStart(_ request: CancelStartRequest, by deadline: ContinuousClock.Instant)
    async throws(RequestFailure) -> CancelStartReply
  func dismissStart(_ startId: UUID, by deadline: ContinuousClock.Instant)
    async throws(RequestFailure) -> DismissStartReply
}

@MainActor protocol RemoteRegistration: AnyObject, Sendable {
  var code: String? { get }
  var isAccepted: Bool { get }

  func finish() async throws(RegistrationFailure) -> any RemoteLink
  func accept(_ code: String)
  func reject(_ code: String) async
  func cancel()
  func suspend()
  func resume()
}

extension MacLink: RemoteLink {}

extension MacRegistration: RemoteRegistration {
  func finish() async throws(RegistrationFailure) -> any RemoteLink { try await run() }
}

@MainActor struct RemoteLinks {
  var makeKey: () throws -> Data
  var key: (Data) throws -> DeviceKey
  var open: (RegisteredMac, DeviceKey) -> any RemoteLink
  var register:
    (
      RegistrationInfo, _ known: RegisteredMac?, String, DeviceKey, RevealCount?,
      _ saving: @escaping (RevealCount) throws -> Void
    ) -> any RemoteRegistration

  static let live = RemoteLinks(
    makeKey: DeviceKey.makeInSecureEnclave, key: DeviceKey.init(inSecureEnclave:),
    open: { MacLink($0, key: $1, access: .whileUnlocked) },
    register: {
      MacRegistration(
        $0, known: $1, deviceName: $2, key: $3, reveals: $4, saving: $5, access: .whileUnlocked)
    })
}
