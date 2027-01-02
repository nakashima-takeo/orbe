import Foundation
import Observation
import OrbeRemoteClient
import OrbeRemoteWire

@testable import OrbeMobile

@MainActor @Observable final class FakeLink: RemoteLink {
  var mac: RegisteredMac
  var status = MacLink.Status.connected {
    didSet {
      if status == .connected && oldValue != .connected { snapshotID = UUID() }
    }
  }
  var state: RemoteState?
  var snapshotID: UUID? = UUID()
  var clockOffset: TimeInterval = 0
  var canStartFromSources = false
  var pushDestination: PushDestination?
  var isActive = false
  var isClosed = false
  var unregisters = true
  var isSilent = false

  @ObservationIgnored var conversations: [Result<RemoteConversation, RequestFailure>] = []
  @ObservationIgnored var screens = ["$ ls"]
  @ObservationIgnored var contents: [String: RemoteRequestContent] = [:]
  @ObservationIgnored var outcome = RemoteAnswerOutcome.accepted
  @ObservationIgnored var replies: [Result<SendInstructionReply, RequestFailure>] = []
  @ObservationIgnored var sources: [Bool: StartSources] = [:]
  @ObservationIgnored var started: Result<StartConversationReply, RequestFailure> = .success(
    StartConversationReply(outcome: .started, tabId: 1))
  @ObservationIgnored var startContent: Result<StartContent, RequestFailure> = .success(
    StartContent(prompt: "直して", source: "issue:7"))
  @ObservationIgnored var cancelled = CancelStartReply.Outcome.cancelled
  @ObservationIgnored var didInstruct: (() -> Void)?
  @ObservationIgnored var registrationFailure: RegistrationFailure?
  private(set) var unanswered = 0
  private(set) var reads = 0
  private(set) var answers: [RemoteRequestAnswer] = []
  private(set) var instructions: [SendInstructionRequest] = []
  private(set) var starts: [StartConversationRequest] = []
  private(set) var cancels: [CancelStartRequest] = []
  private(set) var dismissed: [UUID] = []
  private(set) var marks: [MarkReadRequest] = []
  private(set) var registeredKeys: [Data] = []

  init(_ mac: RegisteredMac, tabs: [RemoteState.Tab] = [], requests: [RemoteRequest] = []) {
    self.mac = mac
    state = RemoteState(workspaces: [.sample], tabs: tabs, requests: requests)
  }

  func replace(_ tabs: [RemoteState.Tab], starts: [RemoteState.Start] = []) {
    guard let state else { return }
    self.state = RemoteState(
      workspaces: state.workspaces, tabs: tabs, requests: state.requests, starts: starts)
  }

  private func respond() async throws(RequestFailure) {
    unanswered += 1
    defer { unanswered -= 1 }
    for await isReleased in Observations({ !self.isSilent || self.isClosed }) where isReleased {
      break
    }
    if isSilent { throw .cancelled }
  }

  func register(_ key: DeviceKey) throws(RegistrationFailure) -> FakeLink {
    registeredKeys.append(key.publicKey)
    if let registrationFailure { throw registrationFailure }
    return self
  }

  func resume() { isActive = true }
  func suspend() {
    isActive = false
    status = .connecting
  }
  func close() { isClosed = true }
  func unregister() async -> Bool {
    if isSilent { _ = try? await respond() }
    close()
    return unregisters
  }

  func content(of requestId: String) async throws(RequestFailure) -> RemoteRequestContent {
    guard let content = contents[requestId] else { throw .notFound }
    return content
  }

  func answer(_ answer: RemoteRequestAnswer) async throws(RequestFailure) -> RemoteAnswerOutcome {
    answers.append(answer)
    try await respond()
    return outcome
  }

  func conversation(of tabId: Int) async throws(RequestFailure) -> RemoteConversation {
    reads += 1
    return try (conversations.count > 1 ? conversations.removeFirst() : conversations[0]).get()
  }

  func screenText(of tabId: Int) async throws(RequestFailure) -> String {
    screens.count > 1 ? screens.removeFirst() : screens[0]
  }

  func instruct(_ request: SendInstructionRequest) async throws(RequestFailure)
    -> SendInstructionReply
  {
    instructions.append(request)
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

  func startSources(in workspaceId: UUID, refresh: Bool) async throws(RequestFailure)
    -> StartSources
  {
    guard let sources = sources[refresh] else { throw .unavailable(message: "") }
    return sources
  }

  func start(_ request: StartConversationRequest) async throws(RequestFailure)
    -> StartConversationReply
  {
    starts.append(request)
    try await respond()
    return try started.get()
  }

  func startContent(of startId: UUID) async throws(RequestFailure) -> StartContent {
    try startContent.get()
  }

  func cancelStart(_ request: CancelStartRequest) async throws(RequestFailure) -> CancelStartReply {
    cancels.append(request)
    return CancelStartReply(outcome: cancelled)
  }

  func dismissStart(_ startId: UUID) async throws(RequestFailure) -> DismissStartReply {
    dismissed.append(startId)
    return DismissStartReply(outcome: .dismissed)
  }
}

extension RemoteMacs {
  static func connected(
    to link: FakeLink, registering new: FakeLink? = nil,
    folder: URL = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString),
    pushKeys: PushKeys = FakePushKeys().keys
  ) throws -> RemoteMacs {
    var store = RegistrationStore(folder: folder)
    try store.save(key: Data([7]), for: link.mac.id)
    try store.save(link.mac)
    let key = DeviceKey(publicKey: Data()) { $0 }
    return RemoteMacs(
      folder: folder,
      links: RemoteLinks(
        makeKey: { Data([7]) }, key: { _ in key }, open: { _, _ in link },
        register: { _, _, _ async throws(RegistrationFailure) in new ?? link }),
      pushKeys: pushKeys, retryInterval: .zero)
  }
}

func registration(of mac: RegisteredMac) throws -> Registration {
  let info = RegistrationInfo(
    macId: mac.id, macName: mac.name, host: mac.host, port: mac.port, macKey: mac.macKey,
    secret: Data([2]), expiresAt: RemoteTimestamp(Date()))
  return Registration(macID: mac.id, macName: mac.name, code: try info.text())
}

extension RegisteredMac {
  static func sample(_ name: String = "MacBook Pro") -> RegisteredMac {
    RegisteredMac(
      id: UUID(), name: name, host: "fd7a:115c:a1e0::1", port: 47_100, macKey: Data([1]))
  }
}

extension RemoteState.Workspace {
  static let sample = Self(id: UUID(), name: "orbe-core", rootPath: "/Users/me/dev/orbe", order: 0)
}

extension RemoteState.Tab {
  static func connectFailure(at seconds: TimeInterval = 5) -> Self {
    .row(
      "done", at: seconds, kind: "harness", message: "接続に失敗しました",
      heldByJob: false, acceptsInstruction: false)
  }

  static func row(
    _ state: String?, at seconds: TimeInterval = 0, id: Int = 1, kind: String = "terminal",
    agent: String? = "claude", message: String? = nil, isDormant: Bool = false,
    heldByJob: Bool = false, acceptsInstruction: Bool? = nil
  ) -> Self {
    Self(
      tabId: id, workspaceId: RemoteState.Workspace.sample.id, order: id, title: "タブ \(id)",
      kind: kind, agent: agent, agentState: state,
      stateChangedAt: state.map { _ in RemoteTimestamp(Date(timeIntervalSince1970: seconds)) },
      message: message, dormant: isDormant, heldByJob: heldByJob,
      acceptsInstruction: acceptsInstruction ?? (isDormant || ["done", "idle"].contains(state)))
  }
}

extension RemoteState.Start {
  static func row(_ id: UUID, _ state: String) -> Self {
    Self(
      startId: id, workspaceId: RemoteState.Workspace.sample.id, agent: "claude", state: state,
      startedAt: RemoteTimestamp(Date(timeIntervalSince1970: 0)), promptExcerpt: "直して",
      number: 7, title: "指示が失われる", message: "理由")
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
