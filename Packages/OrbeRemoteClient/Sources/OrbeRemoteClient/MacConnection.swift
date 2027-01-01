import Foundation
import Network
import OrbeRemoteWire

actor MacConnection {
  enum CallFailure: Error {
    case lost
    case unreadable
    case refused(code: Int, message: String)
  }

  enum Event: Sendable {
    case change(RemoteStateChange)
    case reply(@MainActor @Sendable () -> Void)
  }

  private struct Call {
    let verb: Verb
    let finish: @Sendable (Result<Data, CallFailure>) -> Void
  }

  private static let longestSilence = 15
  private static let chunkLength = 1 << 16

  nonisolated let events: AsyncStream<Event>
  nonisolated let address: IPv6Address
  private nonisolated let output: AsyncStream<Event>.Continuation
  private nonisolated let queue = DispatchSerialQueue(label: "dev.orbe.remote-client")
  private let transport: NWConnection
  private var buffer = LineBuffer()
  private var calls: [Int: Call] = [:]
  private var lastID = 0
  private var hasEnded = false
  private var onQuiet: CheckedContinuation<Void, Never>?

  nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

  init(to address: IPv6Address, port: UInt16) {
    self.address = address
    (events, output) = AsyncStream.makeStream()
    let tcp = NWProtocolTCP.Options()
    tcp.noDelay = true
    // キープアライブは受信の途絶だけを検知する。受信は続くのに送ったデータだけが届かないときは、再送の打ち切りで検知する。
    tcp.connectionDropTime = Self.longestSilence
    tcp.enableKeepalive = true
    tcp.keepaliveInterval = 2
    tcp.keepaliveCount = 3
    tcp.keepaliveIdle = Self.longestSilence - tcp.keepaliveInterval * tcp.keepaliveCount
    transport = NWConnection(
      host: .ipv6(address), port: NWEndpoint.Port(integerLiteral: port),
      using: NWParameters(tls: nil, tcp: tcp))
  }

  nonisolated func open() {
    enqueue { connection in
      connection.transport.stateUpdateHandler = { [weak connection] state in
        switch state {
        case .waiting, .failed, .cancelled: connection?.assumeIsolated { $0.end() }
        case .setup, .preparing, .ready: break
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
    _ verb: Verb, _ params: some Encodable & Sendable,
    then finish: @escaping @MainActor @Sendable (Result<Value, RequestFailure>) -> Void
  ) {
    enqueue { connection in
      connection.post(verb, params) { [output = connection.output] line in
        let result = Self.value(of: Value.self, in: line)
        if case .failure(.lost) = result { return }
        output.yield(.reply { finish(result.mapError(RequestFailure.init)) })
      }
    }
  }

  func call<Value: Decodable & Sendable>(
    _ verb: Verb, _ params: some Encodable & Sendable
  ) async throws(CallFailure) -> Value {
    let line = await withCheckedContinuation { continuation in
      post(verb, params) { continuation.resume(returning: $0) }
    }
    return try Self.value(of: Value.self, in: line).get()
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
    _ verb: Verb, _ params: some Encodable,
    finish: @escaping @Sendable (Result<Data, CallFailure>) -> Void
  ) {
    lastID += 1
    let request = RequestMessage(id: lastID, method: verb.rawValue, params: params)
    guard !hasEnded, let line = try? JSONEncoder().encode(request) else {
      return finish(.failure(.lost))
    }
    calls[lastID] = Call(verb: verb, finish: finish)
    transport.send(content: line + [0x0A], completion: .contentProcessed { _ in })
  }

  private func receive() {
    let length = Self.chunkLength
    transport.receive(minimumIncompleteLength: 1, maximumLength: length) { data, _, isLast, error in
      self.assumeIsolated { $0.didReceive(data, isLast: isLast || error != nil) }
    }
  }

  private func didReceive(_ data: Data?, isLast: Bool) {
    if let data { buffer.append(data) }
    while !hasEnded, let line = buffer.next() { read(line) }
    if isLast || buffer.isTooLong { end() }
    if !hasEnded { receive() }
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

  private func resumeIfQuiet() {
    // Mac は登録解除の応答を送ると接続を切るので、登録解除を送る前にほかの応答を受け取っておく。会話は接続が切れても続くので、開始の応答は待たない。
    guard calls.values.allSatisfy({ $0.verb == .startConversation }) else { return }
    onQuiet?.resume()
    onQuiet = nil
  }

  private func end() {
    guard !hasEnded else { return }
    hasEnded = true
    transport.cancel()
    let unanswered = calls.values
    calls = [:]
    for call in unanswered { call.finish(.failure(.lost)) }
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
