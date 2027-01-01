import Foundation
import OSLog
import Observation
import OrbeRemoteClient
import OrbeRemoteWire

@MainActor @Observable final class RemoteMacs: Macs {
  private static let log = Logger(subsystem: "dev.orbe.ios", category: "push")

  private(set) var links: [any RemoteLink] = []
  var readings = Readings()
  private var answered: [Mac.ID: Set<Mac.Request.ID>] = [:]
  private var endedRequests: [Mac.ID: Set<Mac.Request.ID>] = [:]
  private var sending = 0
  private(set) var isActive = false
  private var foregroundGeneration = 0
  private let make: RemoteLinks
  private let pushKeys: PushKeys
  private let retryInterval: Duration
  @ObservationIgnored private var store: RegistrationStore
  @ObservationIgnored private var deliveries: [UUID: () -> Void] = [:]
  @ObservationIgnored private var unanswered: Set<String> = []
  @ObservationIgnored private var pushToken: String?

  init(
    folder: URL = .applicationSupportDirectory.appending(path: "Registrations"),
    links make: RemoteLinks = .tailnet, pushKeys: PushKeys = .keychain,
    retryInterval: Duration = .seconds(1)
  ) {
    self.make = make
    self.pushKeys = pushKeys
    self.retryInterval = retryInterval
    store = RegistrationStore(folder: folder)
    links = store.entries.compactMap { entry in
      guard let mac = entry.mac, let key = try? make.key(entry.key) else { return nil }
      return make.open(mac, key)
    }
    Task { [weak self] in
      for await macs in Observations({ [weak self] in self?.links.map(\.mac) }) {
        guard let self, let macs else { return }
        for mac in macs { try? store.save(mac) }
      }
    }
  }

  var all: [Mac] {
    links.map { link in
      let id = link.mac.id
      return Mac(link, hiding: answered[id] ?? [], ended: endedRequests[id] ?? [])
    }
  }

  var now: Date { Date() }

  var isInUse: Bool { isActive && !links.isEmpty }

  var foreground: (isActive: Bool, generation: Int) { (isActive, foregroundGeneration) }

  func link(_ mac: Mac.ID) -> (any RemoteLink)? { links.first { $0.mac.id == mac } }

  func resume() {
    guard !isActive else { return }
    isActive = true
    for link in links { link.resume() }
  }

  func suspend() async {
    isActive = false
    foregroundGeneration &+= 1
    await wait(upTo: nil) { [weak self] in self.map { $0.isActive || $0.sending == 0 } ?? true }
    guard !isActive else { return }
    for cancel in deliveries.values { cancel() }
    for link in links { link.suspend() }
  }

  func receive(pushToken: String) {
    self.pushToken = pushToken
    for link in links { link.pushDestination = pushDestination(for: link.mac.id) }
  }

  func answer(_ request: RequestRef, with answer: Answer) async throws(Failure) -> Receipt {
    let outcome = try await send(request.id, to: request.mac) { link throws(RequestFailure) in
      try await link.answer(answer.remote(to: request.id))
    }
    do throws(Failure) {
      let receipt = try Receipt(outcome)
      answered[request.mac, default: []].insert(request.id)
      endedRequests[request.mac, default: []].insert(request.id)
      return receipt
    } catch {
      if error == .undelivered(.closed) || error == .undelivered(.agentEnded) {
        endedRequests[request.mac, default: []].insert(request.id)
      }
      throw error
    }
  }

  func instruct(_ tab: TabRef, _ text: String, attempt: UUID) async throws(Failure) -> Start {
    let before = row(of: tab)?.stateChangedAt
    let request = SendInstructionRequest(tabId: tab.id, text: text, requestId: attempt)
    let reply = try await deliver(
      attempt, to: tab.mac, retryingWhile: { self.row(of: tab)?.acceptsInstruction == true },
      { link throws(RequestFailure) in try await link.instruct(request) })
    switch reply.outcome {
    case .sent:
      readings.expect(text, in: tab)
      await wait { [weak self] in self?.row(of: tab)?.stateChangedAt != before }
      if row(of: tab)?.stateChangedAt == before { await read(.conversation(tab)) }
      return .started
    case .notStarted: return .notStarted(message: reply.message)
    case .failed: throw Failure(reason: reply.message)
    case .unknown:
      await read(.conversation(tab))
      throw .unconfirmed
    }
  }

  func start(
    in workspace: WorkspaceRef, agent: StartOption.ID, prompt: String, attempt: UUID
  ) async throws(Failure) -> (TabRef, Start) {
    let request = StartConversationRequest(
      workspaceId: workspace.id, agent: agent, prompt: prompt, requestId: attempt)
    let reply = try await deliver(attempt, to: workspace.mac) { link throws(RequestFailure) in
      try await link.start(request)
    }
    let tab = reply.tabId.map { TabRef(mac: workspace.mac, id: $0) }
    switch (reply.outcome, tab) {
    case (.started, let tab?), (.notStarted, let tab?):
      await wait { [weak self] in self?.row(of: tab) != nil }
      let start: Start =
        reply.outcome == .started
        ? .started : .notStarted(message: reply.message, at: reply.stateChangedAt?.date)
      return (tab, start)
    case (.failed, _): throw Failure(reason: reply.message)
    case (.unknown, _), (_, nil): throw .unconfirmed
    }
  }

  func markRead(_ tab: TabRef) {
    guard let link = link(tab.mac), let row = row(of: tab), row.agentState == "done",
      let done = row.stateChangedAt, readings.hasRead(tab, as: Mac.Tab(row), at: done)
    else { return }
    sending += 1
    Task {
      _ = try? await link.markRead(MarkReadRequest(tabId: tab.id, stateChangedAt: done))
      sending -= 1
    }
  }

  func registration(from code: String) throws(Registration.CodeFailure) -> Registration {
    do {
      let info = try RegistrationInfo(text: code)
      return Registration(macID: info.macId, macName: info.macName, code: code)
    } catch .newerFormat { throw .newerFormat } catch { throw .unrecognized }
  }

  func register(_ registration: Registration, deviceName: String)
    async throws(Registration.Failure)
  {
    guard let info = try? RegistrationInfo(text: registration.code) else { throw .refused }
    sending += 1
    defer { sending -= 1 }
    let key: DeviceKey
    do { key = try savedKey(for: info.macId) } catch { throw .notSavedOnPhone }
    let link: any RemoteLink
    do { link = try await make.register(info, deviceName, key) } catch {
      throw Registration.Failure(error)
    }
    do { try store.save(link.mac) } catch {
      link.close()
      throw .notSavedOnPhone
    }
    link.pushDestination = pushDestination(for: info.macId)
    if let index = links.firstIndex(where: { $0.mac.id == info.macId }) {
      links[index].close()
      links[index] = link
    } else {
      links.append(link)
    }
    if !isActive { link.suspend() }
  }

  func unregister(_ mac: Mac.ID) async -> Registration.Removal {
    guard let link = link(mac) else { return .confirmed }
    do { try store.remove(mac) } catch { return .notSaved }
    links.removeAll { $0 === link }
    readings.remove(mac)
    answered[mac] = nil
    endedRequests[mac] = nil
    sending += 1
    defer { sending -= 1 }
    let isConfirmed = await link.unregister()
    link.close()
    if self.link(mac) == nil { pushKeys.remove(mac) }
    return isConfirmed ? .confirmed : .unconfirmed
  }

  private func pushDestination(for mac: Mac.ID) -> PushDestination? {
    guard let pushToken else { return nil }
    do {
      let key = try pushKeys.readOrMake(for: mac)
      return PushDestination(
        token: pushToken, environment: .development,
        encryptionKey: key.publicKey.compressedRepresentation)
    } catch {
      Self.log.error("通知の復号の鍵を用意できない: \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }

  private func savedKey(for mac: Mac.ID) throws -> DeviceKey {
    if let data = store.key(for: mac), let key = try? make.key(data) { return key }
    let data = try make.makeKey()
    try store.save(key: data, for: mac)
    return try make.key(data)
  }

  private func deliver<Reply: Sendable>(
    _ attempt: UUID, to mac: Mac.ID, retryingWhile canRetry: @escaping () -> Bool = { false },
    _ work: @escaping (any RemoteLink) async throws(RequestFailure) -> Reply
  ) async throws(Failure) -> Reply {
    let delivery = Task { () async -> Result<Reply, Failure> in
      do throws(Failure) {
        return .success(
          try await send(attempt.uuidString, to: mac, retryingWhile: canRetry, work))
      } catch { return .failure(error) }
    }
    deliveries[attempt] = delivery.cancel
    defer { deliveries[attempt] = nil }
    return try await delivery.value.get()
  }

  private func send<Reply>(
    _ id: String, to mac: Mac.ID, retryingWhile canRetry: () -> Bool = { false },
    _ work: (any RemoteLink) async throws(RequestFailure) -> Reply
  ) async throws(Failure) -> Reply {
    guard let link = link(mac) else { throw .unreachable(.notRegistered) }
    sending += 1
    defer { sending -= 1 }
    do throws(RequestFailure) {
      return try await retrying(while: canRetry) { () throws(RequestFailure) in try await work(link)
      }
    } catch {
      let failure = Failure(error)
      switch failure {
      case .noResponse:
        guard links.contains(where: { $0 === link }) else { throw .unconfirmed }
        unanswered.insert(id)
      case .unreachable where unanswered.contains(id): throw .noResponse
      default: break
      }
      throw failure
    }
  }

  func retrying<Reply>(
    while canRetry: () -> Bool, _ work: () async throws(RequestFailure) -> Reply
  ) async throws(RequestFailure) -> Reply {
    for _ in 0..<3 {
      do throws(RequestFailure) { return try await work() } catch {
        guard case .unavailable = error, canRetry() else { throw error }
      }
      try? await Task.sleep(for: retryInterval)
    }
    return try await work()
  }

  func row(of tab: TabRef) -> RemoteState.Tab? {
    link(tab.mac)?.state?.tabs.first { $0.tabId == tab.id }
  }

  private func wait(
    upTo limit: Duration? = .seconds(5), until isReady: @escaping @MainActor @Sendable () -> Bool
  ) async {
    let waiting = Task { for await ready in Observations({ isReady() }) where ready { return } }
    let timer = limit.map { limit in
      Task {
        try? await Task.sleep(for: limit)
        waiting.cancel()
      }
    }
    await withTaskCancellationHandler {
      await waiting.value
    } onCancel: {
      waiting.cancel()
    }
    timer?.cancel()
  }
}
