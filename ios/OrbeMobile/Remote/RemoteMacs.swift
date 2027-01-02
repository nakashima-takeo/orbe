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
  private var registering: (any RemoteRegistration)?
  private(set) var isActive = false
  private var foregroundGeneration = 0
  private let make: RemoteLinks
  private let pushKeys: PushKeys
  private let retryInterval: Duration
  private let listTimeout: Duration
  @ObservationIgnored private var store: RegistrationStore
  @ObservationIgnored private var unanswered: Set<String> = []
  @ObservationIgnored private var pushToken: String?
  @ObservationIgnored private var unregistering: [any RemoteLink] = []

  init(
    folder: URL = .applicationSupportDirectory.appending(path: "Registrations"),
    links make: RemoteLinks = .live, pushKeys: PushKeys = .keychain,
    retryInterval: Duration = .seconds(1), listTimeout: Duration = .seconds(5)
  ) {
    self.make = make
    self.pushKeys = pushKeys
    self.retryInterval = retryInterval
    self.listTimeout = listTimeout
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
    registering?.resume()
  }

  func suspend() async {
    isActive = false
    foregroundGeneration &+= 1
    await wait(upTo: nil) { [weak self] in self.map { $0.isActive || !$0.isSending } ?? true }
    guard !isActive else { return }
    for link in links + unregistering { link.suspend() }
    registering?.suspend()
  }

  private var isSending: Bool { sending > 0 || registering.map { $0.code == nil } ?? false }

  func receive(pushToken: String) {
    self.pushToken = pushToken
    for link in links { link.pushDestination = pushDestination(for: link.mac.id) }
  }

  func answer(_ request: RequestRef, with answer: Answer) async throws(Failure) -> Receipt {
    let outcome = try await send(
      request.id, to: request.mac,
      { link, deadline throws(RequestFailure) in
        try await link.answer(answer.remote(to: request.id), by: deadline)
      })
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

  func instruct(_ tab: TabRef, _ text: String, attempt: UUID) async throws(Failure)
    -> InstructionResult
  {
    let before = row(of: tab)?.stateChangedAt
    let conversation = readings.conversations[tab]?.conversation
    let request = SendInstructionRequest(tabId: tab.id, text: text, requestId: attempt)
    let reply = try await send(
      attempt.uuidString, to: tab.mac,
      retryingWhile: { self.row(of: tab)?.acceptsInstruction == true },
      { link, deadline throws(RequestFailure) in
        try await link.instruct(request, by: deadline)
      })
    switch reply.outcome {
    case .sent:
      readings.expect(text, in: tab, after: conversation)
      await wait { [weak self] in self?.row(of: tab)?.stateChangedAt != before }
      if row(of: tab)?.stateChangedAt == before { await read(.conversation(tab)) }
      return .started
    case .notStarted: return .notStarted(message: reply.message)
    case .failed: throw Failure(reason: reply.message)
    case .queued, .unknown:
      await read(.conversation(tab))
      throw .unconfirmed
    }
  }

  func markRead(_ tab: TabRef) {
    guard let link = link(tab.mac), let row = row(of: tab), row.agentState == "done",
      let done = row.stateChangedAt, readings.hasRead(tab, as: Mac.Tab(row), at: done)
    else { return }
    sendMarkRead(tab, at: done, on: link)
  }

  func markRead(_ tab: TabRef, at date: Date) {
    guard let link = link(tab.mac), let row = row(of: tab), row.agentState == "done",
      let done = row.stateChangedAt, done.date == date
    else { return }
    sendMarkRead(tab, at: done, on: link)
  }

  private func sendMarkRead(_ tab: TabRef, at done: RemoteTimestamp, on link: any RemoteLink) {
    sending += 1
    Task {
      _ = try? await link.markRead(MarkReadRequest(tabId: tab.id, stateChangedAt: done))
      sending -= 1
    }
  }

  func registration(from code: String) throws(Registration.CodeFailure) -> Registration {
    do {
      let info = try RegistrationInfo(text: code)
      let known = link(info.macId)?.mac
      return Registration(
        macID: info.macId, macName: info.macName, code: code,
        macWithChangedKey: known.flatMap { $0.macKey == info.macKey ? nil : $0.name })
    } catch .newerFormat { throw .newerFormat } catch { throw .unrecognized }
  }

  var deviceName: String? { store.deviceName }

  func register(_ registration: Registration, deviceName: String)
    async throws(Registration.Failure) -> Registration.Outcome
  {
    guard let info = try? RegistrationInfo(text: registration.code) else { throw .refused }
    let key: DeviceKey
    do { key = try savedKey(for: info.macId) } catch { throw .notSavedOnPhone }
    cancelRegistration()
    let known = self.link(info.macId)?.mac
    let attempt = make.register(info, known, deviceName, key, store[info.macId]?.reveals) {
      try self.store.save($0, for: info.macId)
    }
    registering = attempt
    defer { if registering === attempt { registering = nil } }
    let link: any RemoteLink
    do { link = try await attempt.finish() } catch { throw Registration.Failure(error) }
    do {
      try store.save(deviceName: deviceName)
      try store.save(link.mac)
    } catch {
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
    return link.mac.linkSecret == known?.linkSecret ? .endpointChanged : .registered
  }

  var confirmation: Registration.Confirmation? {
    guard let registering, let code = registering.code else { return nil }
    return Registration.Confirmation(number: code, isAccepted: registering.isAccepted)
  }

  func accept(_ confirmation: Registration.Confirmation) {
    registering?.accept(confirmation.number)
  }

  func reject(_ confirmation: Registration.Confirmation) async {
    sending += 1
    defer { sending -= 1 }
    await registering?.reject(confirmation.number)
  }

  func cancelRegistration() { registering?.cancel() }

  func unregister(_ mac: Mac.ID) async -> Registration.Removal {
    guard let link = link(mac) else { return .confirmed }
    do { try store.remove(mac) } catch { return .notSaved }
    links.removeAll { $0 === link }
    readings.remove(mac)
    answered[mac] = nil
    endedRequests[mac] = nil
    pushKeys.remove(mac)
    unregistering.append(link)
    sending += 1
    defer {
      unregistering.removeAll { $0 === link }
      sending -= 1
    }
    let isConfirmed = await link.unregister()
    link.close()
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
    if let data = store[mac]?.key, let key = try? make.key(data) { return key }
    let data = try make.makeKey()
    try store.save(key: data, for: mac)
    return try make.key(data)
  }

  func send<Reply>(
    _ id: String, to mac: Mac.ID, retryingWhile canRetry: () -> Bool = { false },
    _ work: (any RemoteLink, ContinuousClock.Instant) async throws(RequestFailure) -> Reply
  ) async throws(Failure) -> Reply {
    guard let link = link(mac) else { throw .unreachable(.notRegistered) }
    sending += 1
    defer { sending -= 1 }
    let deadline = link.makeDeadline()
    do throws(RequestFailure) {
      return try await retrying(while: canRetry, by: deadline) { () throws(RequestFailure) in
        try await work(link, deadline)
      }
    } catch {
      let failure = Failure(error)
      switch failure {
      case .noResponse:
        unanswered.insert(id)
        guard links.contains(where: { $0 === link }) else { throw .unconfirmed }
      case .unreachable where unanswered.contains(id): throw .noResponse
      default: break
      }
      throw failure
    }
  }

  func confirm(
    _ failure: Failure, sentOver link: (any RemoteLink)?, isListed: () -> Bool
  ) async throws(Failure) {
    guard let link, failure == .noResponse || failure == .unconfirmed else { throw failure }
    if !isListed() { await waitForList(of: link.mac.id) }
    if isListed() { return }
    let current = self.link(link.mac.id)
    let isUnanswered = failure == .noResponse || current !== link
    // 登録し直すと、Mac が前の要求の記録を消していることがある。
    let keepsRecord = current?.mac.linkSecret == link.mac.linkSecret
    throw isUnanswered && keepsRecord ? .unlisted : .unconfirmed
  }

  func waitForList(of mac: Mac.ID) async {
    await wait(upTo: nil) { [weak self] in
      guard let link = self?.link(mac) else { return true }
      return link.status == .connected && link.state != nil
    }
  }

  func retrying<Reply>(
    while canRetry: () -> Bool, by deadline: ContinuousClock.Instant? = nil,
    _ work: () async throws(RequestFailure) -> Reply
  ) async throws(RequestFailure) -> Reply {
    for _ in 0..<3 {
      do throws(RequestFailure) { return try await work() } catch {
        guard case .unavailable = error, canRetry() else { throw error }
        // 期限を過ぎてから送り直すと、断られた理由が「接続できない」に替わる。
        if let deadline, ContinuousClock.now + retryInterval >= deadline { throw error }
      }
      try? await Task.sleep(for: retryInterval)
    }
    return try await work()
  }

  func row(of tab: TabRef) -> RemoteState.Tab? {
    link(tab.mac)?.state?.tabs.first { $0.tabId == tab.id }
  }

  func wait(until isReady: @escaping @MainActor @Sendable () -> Bool) async {
    await wait(upTo: listTimeout, until: isReady)
  }

  func wait(upTo limit: Duration?, until isReady: @escaping @MainActor @Sendable () -> Bool) async {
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
