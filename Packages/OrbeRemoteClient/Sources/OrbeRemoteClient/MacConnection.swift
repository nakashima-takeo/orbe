import Foundation
import Network
import OSLog
import OrbeRemoteWire

actor MacConnection {
  struct Endpoint: Sendable {
    let host: String
    let port: UInt16
    let macKey: PeerPublicKey
    let secret: RegistrationSecret

    var text: String { RemoteEndpoint.text(host: host, port: port) }
  }

  enum SecuringFailure: Error {
    // 2 通目が届く前に、相手が閉じた。
    case turnedAway
    case notListening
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

  private static let chunkLength = 1 << 16
  private static let longestUnsent = 8 << 20
  private static let log = Logger(subsystem: "dev.orbe.ios", category: "link")

  nonisolated let endpoint: Endpoint
  nonisolated let events: AsyncStream<Event>
  private nonisolated let output: AsyncStream<Event>.Continuation
  private nonisolated let queue = DispatchSerialQueue(label: "dev.orbe.remote-client")
  private let key: DeviceKey
  private let clock: SteadyClock
  private let transport: NWConnection
  private var stage = Stage.opening
  private var timer: (deadline: ContinuousClock.Instant, task: Task<Void, Never>)?
  private var unsentCount = 0
  private var buffer = LineBuffer()
  private var calls: [Int: Call] = [:]
  private var lastID = 0
  private var onSecured: CheckedContinuation<Void, Never>?
  private var onQuiet: CheckedContinuation<Void, Never>?

  nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

  init?(to endpoint: Endpoint, key: DeviceKey, clock: SteadyClock) {
    guard let address = IPv6Address(endpoint.host) else { return nil }
    self.endpoint = endpoint
    self.key = key
    self.clock = clock
    (events, output) = AsyncStream.makeStream()
    let tcp = NWProtocolTCP.Options()
    tcp.noDelay = true
    transport = NWConnection(
      host: .ipv6(address), port: NWEndpoint.Port(integerLiteral: endpoint.port),
      using: NWParameters(tls: nil, tcp: tcp))
  }

  nonisolated func open() {
    enqueue { connection in
      connection.transport.stateUpdateHandler = { [weak connection] state in
        switch state {
        case .ready: connection?.assumeIsolated { $0.shakeHands() }
        case .waiting(let error), .failed(let error):
          connection?.assumeIsolated { $0.end(Self.failure(for: error)) }
        case .cancelled: connection?.assumeIsolated { $0.end() }
        case .setup, .preparing: break
        @unknown default: break
        }
      }
      connection.transport.start(queue: connection.queue)
      connection.receive()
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
        with: endpoint.macKey, by: endpoint.secret, queue: queue, now: { [clock] in clock.now })
      stage = .handshake(handshake)
      transmit(handshake.takeOutput())
      schedule(handshake.deadline)
    } catch {
      fail(error)
    }
  }

  private func receive() {
    let length = Self.chunkLength
    transport.receive(minimumIncompleteLength: 1, maximumLength: length) { data, _, isLast, error in
      let ending = error.map(Self.failure) ?? (isLast ? .turnedAway : nil)
      self.assumeIsolated { $0.didReceive(data, then: ending) }
    }
  }

  private func didReceive(_ data: Data?, then ending: SecuringFailure?) {
    switch stage {
    case .opening: break
    case .handshake(let handshake): if let data { finish(handshake, with: data) }
    case .secured:
      proceed { channel throws(SecureChannelFailure) in
        if let data { channel.append(data) }
        try read(from: channel)
      }
    case .ended: return
    }
    if let ending { return end(ending) }
    if case .ended = stage { return }
    receive()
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
    transport.send(
      content: bytes,
      completion: .contentProcessed { _ in
        self.assumeIsolated { $0.unsentCount -= bytes.count }
      })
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
    if case .ended = stage { return }
    stage = .ended(failure)
    timer?.task.cancel()
    timer = nil
    transport.cancel()
    let unanswered = calls.values
    calls = [:]
    for call in unanswered { call.finish(.failure(.lost)) }
    reportStage()
    resumeIfQuiet()
    output.finish()
  }

  private static func failure(for error: NWError) -> SecuringFailure {
    switch error {
    case .posix(.ECONNRESET): .turnedAway
    case .posix(.ECONNREFUSED): .notListening
    default: .lost
    }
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
