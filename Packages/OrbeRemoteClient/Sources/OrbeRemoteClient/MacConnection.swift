import Foundation
import OSLog
import OrbeRemoteWire

actor MacConnection {
  struct Destination: Sendable {
    let endpoint: RemoteEndpoint
    let macKey: PeerPublicKey
    let secret: RegistrationSecret
  }

  enum SecuringFailure: Error, Equatable {
    case unreachable(UnreachableReason)
    case notListening
    // 2 通目が届く前に、相手が閉じた。
    case turnedAway
    case lost
  }

  enum CallFailure: Error {
    case lost
    case unreadable
    case refused(code: Int, message: String)
  }

  enum Event: Sendable {
    case change(RemoteStateChange)
    case reply(@MainActor @Sendable () -> Void)
  }

  private enum Stage {
    case opening
    case handshake(DeviceHandshake)
    case secured(SecureChannel)
    case ended(SecuringFailure)
  }

  private struct Call {
    let verb: Verb
    let finish: @Sendable (Result<Data, CallFailure>) -> Void
  }

  private static let longestUnsent = 8 << 20
  private static let log = Logger(subsystem: "dev.orbe.ios", category: "link")

  nonisolated let destination: Destination
  nonisolated let events: AsyncStream<Event>
  private nonisolated let output: AsyncStream<Event>.Continuation
  private nonisolated let queue = DispatchSerialQueue(label: "dev.orbe.remote-client")
  private let key: DeviceKey
  private let clock: SteadyClock
  private let transport: any Transport
  private var stage = Stage.opening
  private var timer: (deadline: ContinuousClock.Instant, task: Task<Void, Never>)?
  private var unsentCount = 0
  private var buffer = LineBuffer()
  private var calls: [Int: Call] = [:]
  private var lastID = 0
  private var onSecured: CheckedContinuation<Void, Never>?
  private var onQuiet: CheckedContinuation<Void, Never>?

  nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

  init?(to destination: Destination, key: DeviceKey, clock: SteadyClock) {
    switch destination.endpoint {
    case .tailscale(let host, let port):
      guard let tcp = TailscaleTransport(host: host, port: port, queue: queue) else { return nil }
      transport = tcp
    case .relay(let url):
      transport = RelayTransport(
        socket: RelaySocket(to: url, as: .device(destination.secret), queue: queue))
    }
    self.destination = destination
    self.key = key
    self.clock = clock
    (events, output) = AsyncStream.makeStream()
  }

  nonisolated func open() {
    enqueue { connection in
      connection.transport.open { [weak connection] event in
        connection?.assumeIsolated { $0.handle(event) }
      }
    }
  }

  nonisolated func close() {
    enqueue { $0.end() }
  }

  nonisolated func send<Value: Decodable & Sendable>(
    _ verb: Verb, _ params: some Encodable & Sendable, by deadline: ContinuousClock.Instant? = nil,
    then finish: @escaping @MainActor @Sendable (Result<Value, RequestFailure>) -> Void
  ) {
    enqueue { connection in
      connection.post(verb, params, by: deadline) { [output = connection.output] line in
        let result = Self.value(of: Value.self, in: line)
        if case .failure(.lost) = result { return }
        output.yield(.reply { finish(result.mapError(RequestFailure.init)) })
      }
    }
  }

  func secure() async throws(SecuringFailure) -> SecureSession {
    await withCheckedContinuation { continuation in
      onSecured = continuation
      reportStage()
    }
    switch stage {
    case .secured(let channel): return channel.session
    case .ended(let failure): throw failure
    case .opening, .handshake: throw .lost
    }
  }

  func call<Value: Decodable & Sendable>(
    _ verb: Verb, _ params: some Encodable & Sendable
  ) async throws(CallFailure) -> Value {
    try await reply(to: verb, params).get()
  }

  func reply<Value: Decodable & Sendable>(
    to verb: Verb, _ params: some Encodable & Sendable
  ) async -> Result<Value, CallFailure> {
    let line = await withCheckedContinuation { continuation in
      post(verb, params) { continuation.resume(returning: $0) }
    }
    return Self.value(of: Value.self, in: line)
  }

  func unregister() async throws(CallFailure) {
    await withCheckedContinuation { continuation in
      onQuiet = continuation
      resumeIfQuiet()
    }
    let _: Nothing = try await call(.unregister, Nothing())
  }

  private nonisolated func enqueue(_ work: @escaping @Sendable (isolated MacConnection) -> Void) {
    queue.async { self.assumeIsolated(work) }
  }

  private func post(
    _ verb: Verb, _ params: some Encodable, by deadline: ContinuousClock.Instant? = nil,
    finish: @escaping @Sendable (Result<Data, CallFailure>) -> Void
  ) {
    lastID += 1
    let request = RequestMessage(id: lastID, method: verb.rawValue, params: params)
    guard case .secured = stage, let line = try? JSONEncoder().encode(request) else {
      return finish(.failure(.lost))
    }
    calls[lastID] = Call(verb: verb, finish: finish)
    proceed { channel throws(SecureChannelFailure) in
      try channel.send(line + [0x0A], sealedBy: deadline)
    }
  }

  private func shakeHands() {
    guard case .opening = stage else { return }
    do throws(SecureChannelFailure) {
      let handshake = try key.handshake(
        with: destination.macKey, by: destination.secret, queue: queue,
        now: { [clock] in clock.now })
      stage = .handshake(handshake)
      transmit(handshake.takeOutput())
      schedule(handshake.deadline)
    } catch {
      fail(error)
    }
  }

  private func handle(_ event: TransportEvent) {
    switch event {
    case .opened:
      shakeHands()
      receive()
    case .received(let data):
      didReceive(data)
      receive()
    case .ended(let failure): end(failure)
    }
  }

  private func receive() {
    if case .ended = stage { return }
    transport.receive { event in self.assumeIsolated { $0.handle(event) } }
  }

  private func didReceive(_ data: Data) {
    switch stage {
    case .opening, .ended: break
    case .handshake(let handshake): finish(handshake, with: data)
    case .secured:
      proceed { channel throws(SecureChannelFailure) in
        channel.append(data)
        try read(from: channel)
      }
    }
  }

  private func finish(_ handshake: DeviceHandshake, with data: Data) {
    do throws(SecureChannelFailure) {
      guard let channel = try handshake.receive(data) else { return }
      stage = .secured(channel)
      proceed { channel throws(SecureChannelFailure) in try read(from: channel) }
      reportStage()
    } catch {
      fail(error)
    }
  }

  private func proceed(_ work: (SecureChannel) throws(SecureChannelFailure) -> Void) {
    guard case .secured(let channel) = stage else { return }
    do throws(SecureChannelFailure) {
      try work(channel)
    } catch {
      return fail(error)
    }
    guard case .secured = stage else { return }
    transmit(channel.takeOutput())
    schedule(channel.deadline)
  }

  private func read(from channel: SecureChannel) throws(SecureChannelFailure) {
    while case .secured = stage, let content = try channel.next() {
      buffer.append(content.bytes)
      while case .secured = stage, let line = buffer.next() { read(line) }
      if buffer.isTooLong { end() }
    }
  }

  private func transmit(_ bytes: Data) {
    guard !bytes.isEmpty else { return }
    unsentCount += bytes.count
    guard unsentCount <= Self.longestUnsent else { return end() }
    transport.send(bytes) { self.assumeIsolated { $0.unsentCount -= bytes.count } }
  }

  private func schedule(_ deadline: ContinuousClock.Instant) {
    if case .ended = stage { return }
    guard timer?.deadline != deadline else { return }
    timer?.task.cancel()
    timer = (
      deadline,
      Task { [clock, weak self] in
        do { try await clock.sleep(until: deadline) } catch { return }
        await self?.timeDidPass(deadline)
      }
    )
  }

  private func timeDidPass(_ deadline: ContinuousClock.Instant) {
    guard timer?.deadline == deadline else { return }
    timer = nil
    if case .handshake = stage { return fail(.timedOut) }
    proceed { channel throws(SecureChannelFailure) in try channel.advance() }
  }

  private func read(_ line: Data) {
    guard let message = try? JSONDecoder().decode(ReceivedMessage.self, from: line) else {
      return end()
    }
    if let id = message.id {
      let refusal = message.error.map { CallFailure.refused(code: $0.code, message: $0.message) }
      calls.removeValue(forKey: id)?.finish(refusal.map { .failure($0) } ?? .success(line))
      resumeIfQuiet()
    } else if message.method == "state_changed" {
      guard let change = try? JSONDecoder().decode(StateChangedMessage.self, from: line) else {
        return end()
      }
      output.yield(.change(change.params))
    } else if message.method == nil {
      end()
    }
  }

  private func reportStage() {
    switch stage {
    case .opening, .handshake: break
    case .secured, .ended:
      onSecured?.resume()
      onSecured = nil
    }
  }

  private func resumeIfQuiet() {
    // Mac は登録解除の応答を送ると接続を切るので、登録解除を送る前にほかの応答を受け取っておく。会話は接続が切れても続くので、開始の応答は待たない。
    guard calls.values.allSatisfy({ $0.verb == .startConversation }) else { return }
    onQuiet?.resume()
    onQuiet = nil
  }

  private func fail(_ failure: SecureChannelFailure) {
    if case .ended = stage { return }
    Self.log.notice("Mac との接続を切った: \(String(describing: failure), privacy: .public)")
    end()
  }

  private func end(_ failure: SecuringFailure = .lost) {
    switch stage {
    case .ended: return
    case .opening where failure == .lost:
      stage = .ended(.unreachable(destination.endpoint.unreachableReason))
    case .opening, .handshake, .secured: stage = .ended(failure)
    }
    timer?.task.cancel()
    timer = nil
    transport.close()
    let unanswered = calls.values
    calls = [:]
    for call in unanswered { call.finish(.failure(.lost)) }
    reportStage()
    resumeIfQuiet()
    output.finish()
  }

  private static func value<Value: Decodable>(
    of _: Value.Type, in line: Result<Data, CallFailure>
  ) -> Result<Value, CallFailure> {
    line.flatMap { line in
      Result { try JSONDecoder().decode(ReplyMessage<Value>.self, from: line).result }
        .mapError { _ in .unreadable }
    }
  }
}
