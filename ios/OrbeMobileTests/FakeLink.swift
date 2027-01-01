import CryptoKit
import Foundation
import Observation
import OrbeRemoteClient
import OrbeRemoteWire

@testable import OrbeMobile

@MainActor @Observable final class FakeLink: RemoteLink {
  var mac: RegisteredMac
  var status = MacLink.Status.connected
  var state: RemoteState?
  var clockOffset: TimeInterval = 0
  var pushDestination: PushDestination?
  var isActive = true
  var isClosed = false
  var unregisters = true
  var isSilent = false

  @ObservationIgnored var conversations: [Result<RemoteConversation, RequestFailure>] = []
  @ObservationIgnored var contents: [String: RemoteRequestContent] = [:]
  @ObservationIgnored var outcome = RemoteAnswerOutcome.accepted
  @ObservationIgnored var replies: [Result<SendInstructionReply, RequestFailure>] = []
  @ObservationIgnored var started = StartConversationReply(outcome: .started, tabId: 1)
  @ObservationIgnored var didInstruct: (() -> Void)?
  private(set) var unanswered = 0
  private(set) var reads = 0
  private(set) var answers: [RemoteRequestAnswer] = []
  private(set) var instructions: [SendInstructionRequest] = []
  private(set) var marks: [MarkReadRequest] = []
  private(set) var deadlines: [ContinuousClock.Instant] = []

  init(_ mac: RegisteredMac, tabs: [RemoteState.Tab] = [], requests: [RemoteRequest] = []) {
    self.mac = mac
    state = RemoteState(workspaces: [.sample], tabs: tabs, requests: requests)
  }

  func replace(_ tabs: [RemoteState.Tab]) {
    guard let state else { return }
    self.state = RemoteState(workspaces: state.workspaces, tabs: tabs, requests: state.requests)
  }

  private func respond() async throws(RequestFailure) {
    unanswered += 1
    defer { unanswered -= 1 }
    for await isOver in Observations({ !self.isSilent || self.isClosed || !self.isActive })
    where isOver {
      break
    }
    guard isSilent else { return }
    if isClosed { throw .cancelled }
    throw .unreachable(.noResponse, wasSent: true)
  }

  func resume() { isActive = true }
  func suspend() { isActive = false }
  func close() { isClosed = true }
  func unregister() async -> Bool {
    close()
    return unregisters
  }

  func makeDeadline() -> ContinuousClock.Instant { .now + .seconds(15) }

  func content(of requestId: String) async throws(RequestFailure) -> RemoteRequestContent {
    guard let content = contents[requestId] else { throw .notFound }
    return content
  }

  func answer(_ answer: RemoteRequestAnswer, by deadline: ContinuousClock.Instant)
    async throws(RequestFailure) -> RemoteAnswerOutcome
  {
    answers.append(answer)
    try await respond()
    return outcome
  }

  func conversation(of tabId: Int) async throws(RequestFailure) -> RemoteConversation {
    reads += 1
    return try (conversations.count > 1 ? conversations.removeFirst() : conversations[0]).get()
  }

  func screenText(of tabId: Int) async throws(RequestFailure) -> String { "$ ls" }

  func instruct(_ request: SendInstructionRequest, by deadline: ContinuousClock.Instant)
    async throws(RequestFailure) -> SendInstructionReply
  {
    instructions.append(request)
    deadlines.append(deadline)
    try await respond()
    let reply = try replies.removeFirst().get()
    didInstruct?()
    return reply
  }

  func markRead(_ request: MarkReadRequest) async throws(RequestFailure) -> MarkReadReply {
    marks.append(request)
    return MarkReadReply(outcome: .read)
  }

  func startOptions(in workspaceId: UUID) async throws(RequestFailure) -> StartOptions {
    StartOptions(agents: [
      .init(id: "claude", isDefault: true), .init(id: "harness", isDefault: false),
    ])
  }

  func start(_ request: StartConversationRequest, by deadline: ContinuousClock.Instant)
    async throws(RequestFailure) -> StartConversationReply
  {
    try await respond()
    return started
  }
}

@MainActor @Observable final class FakeRegistration: RemoteRegistration {
  var code: String?
  private(set) var isAccepted = false
  private(set) var isActive = true
  @ObservationIgnored var reveals: RevealCount?
  private var result: Result<FakeLink, RegistrationFailure>?

  // 結果を渡すまで、番号を出したまま待つ。
  init(_ result: Result<FakeLink, RegistrationFailure>? = nil, showing code: String? = nil) {
    self.result = result
    self.code = code
  }

  func end(_ result: Result<FakeLink, RegistrationFailure>) { self.result = self.result ?? result }

  func finish() async throws(RegistrationFailure) -> any RemoteLink {
    for await result in Observations({ self.result }) {
      if let result { return try result.get() }
    }
    throw .cancelled
  }

  func accept(_ code: String) { if code == self.code { isAccepted = true } }
  func reject(_ code: String) async { if code == self.code { end(.failure(.rejected)) } }
  func cancel() { end(.failure(.cancelled)) }
  func suspend() { isActive = false }
  func resume() { isActive = true }
}

extension DeviceKey {
  static let sample = DeviceKey(P256.KeyAgreement.PrivateKey())
}

extension PeerPublicKey {
  static func sample() -> PeerPublicKey { PeerPublicKey(P256.KeyAgreement.PrivateKey().publicKey) }
}

extension RegistrationSecret {
  static func link() -> RegistrationSecret { RegistrationSecret(.remoteNonce(), for: .link)! }
}

extension RevealCount {
  static func sample(_ count: Int) throws -> RevealCount {
    let text = #"{"registrationId":"AAAA","count":\#(count)}"#
    return try JSONDecoder().decode(RevealCount.self, from: Data(text.utf8))
  }
}

extension RemoteMacs {
  static func connected(to link: FakeLink) throws -> RemoteMacs {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    var store = RegistrationStore(folder: folder)
    try store.save(key: Data([7]), for: link.mac.id)
    try store.save(link.mac)
    return RemoteMacs(
      folder: folder,
      links: RemoteLinks(
        makeKey: { Data([7]) }, key: { _ in .sample }, open: { _, _ in link },
        register: { _, _, _, _, _ in FakeRegistration(.success(link)) }),
      pushKeys: FakePushKeys().keys, retryInterval: .zero)
  }
}

extension RegisteredMac {
  static func sample(_ name: String = "MacBook Pro") -> RegisteredMac {
    RegisteredMac(
      id: UUID(), name: name, host: "fd7a:115c:a1e0::1", port: 47_100, macKey: .sample(),
      linkSecret: .link())
  }
}

extension RemoteState.Workspace {
  static let sample = Self(id: UUID(), name: "orbe-core", rootPath: "/Users/me/dev/orbe", order: 0)
}

extension RemoteState.Tab {
  static func row(
    _ state: String?, at seconds: TimeInterval = 0, id: Int = 1, kind: String = "terminal",
    agent: String? = "claude", message: String? = nil, isDormant: Bool = false
  ) -> Self {
    Self(
      tabId: id, workspaceId: RemoteState.Workspace.sample.id, order: id, title: "タブ \(id)",
      kind: kind, agent: agent, agentState: state,
      stateChangedAt: state.map { _ in RemoteTimestamp(Date(timeIntervalSince1970: seconds)) },
      message: message, dormant: isDormant, heldByJob: false,
      acceptsInstruction: isDormant || ["done", "idle"].contains(state))
  }
}

extension RemoteRequest {
  static func permission(
    _ id: String, tab: Int? = 1, job: Job? = nil, background: Background? = nil,
    kind: String? = "permission", heading: String? = "ls", answerable: Bool = true
  ) -> RemoteRequest {
    RemoteRequest(
      requestId: id, tabId: tab, job: job, background: background, agent: "claude", kind: kind,
      heading: heading, raisedAt: RemoteTimestamp(Date(timeIntervalSince1970: 0)),
      answerable: answerable, reason: nil)
  }
}
