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
  var pushDestination: PushDestination? { get set }

  func resume()
  func suspend()
  func close()
  func unregister() async -> Bool

  func content(of requestId: String) async throws(RequestFailure) -> RemoteRequestContent
  func answer(_ answer: RemoteRequestAnswer) async throws(RequestFailure) -> RemoteAnswerOutcome
  func conversation(of tabId: Int) async throws(RequestFailure) -> RemoteConversation
  func screenText(of tabId: Int) async throws(RequestFailure) -> String
  func instruct(_ request: SendInstructionRequest) async throws(RequestFailure)
    -> SendInstructionReply
  func markRead(_ request: MarkReadRequest) async throws(RequestFailure) -> MarkReadReply
  func startOptions(in workspaceId: UUID) async throws(RequestFailure) -> StartOptions
  func startSources(in workspaceId: UUID, refresh: Bool) async throws(RequestFailure)
    -> StartSources
  func start(_ request: StartConversationRequest) async throws(RequestFailure)
    -> StartConversationReply
  func startContent(of startId: UUID) async throws(RequestFailure) -> StartContent
  func cancelStart(_ request: CancelStartRequest) async throws(RequestFailure) -> CancelStartReply
  func dismissStart(_ startId: UUID) async throws(RequestFailure) -> DismissStartReply
}

extension MacLink: RemoteLink {}

@MainActor struct RemoteLinks {
  var makeKey: () throws -> Data
  var key: (Data) throws -> DeviceKey
  var open: (RegisteredMac, DeviceKey) -> any RemoteLink
  var register:
    (RegistrationInfo, String, DeviceKey) async throws(RegistrationFailure) -> any RemoteLink

  static let tailnet = RemoteLinks(
    makeKey: DeviceKey.makeInSecureEnclave, key: DeviceKey.init(inSecureEnclave:),
    open: { MacLink($0, key: $1) },
    register: { info, name, key async throws(RegistrationFailure) in
      try await MacLink.register(info, deviceName: name, key: key)
    })
}
