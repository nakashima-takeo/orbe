import Foundation
import OrbeRemoteWire

@MainActor
final class RemoteVisitor {
  private static let longestSilence: TimeInterval = 10

  let channel: RemoteChannel
  private weak var access: RemoteAccess?
  private var framer = LineFramer(maxLineBytes: RemoteChannel.longestVisit)
  private(set) var session: SecureSession?
  private var handled: Set<String> = []
  private var requestId: Int?
  private var cancelTimeout: () -> Void = {}
  private(set) var isLeaving = false

  init(channel: RemoteChannel, access: RemoteAccess) {
    self.channel = channel
    self.access = access
  }

  func start(_ clock: TimerClock) {
    cancelTimeout = clock.schedule(clock.now() + Self.longestSilence, .main) { [weak self] in
      MainActor.assumeIsolated { self?.end() }
    }
    channel.start { [weak self] in self?.didFinishHandshake($0) }
  }

  func reply(_ result: some Encodable) {
    guard let id = requestId else { return }
    requestId = nil
    write(Reply(id: id, result: result))
  }

  func refuse(_ error: ControlError) {
    guard !isLeaving else { return }
    isLeaving = true
    cancelTimeout()
    if let id = requestId { write(Refusal(id: id, error: .init(error))) }
    channel.closeAfterDelivery()
  }

  func end() {
    channel.close()
    leave()
  }

  func leave() {
    isLeaving = true
    cancelTimeout()
    access?.didLeave(self)
  }

  private func didFinishHandshake(_ session: SecureSession?) {
    guard !isLeaving else { return }
    guard let session, access?.awaits(session) == true else { return end() }
    self.session = session
    channel.open(for: self)
  }

  private func receive(_ bytes: Data, validUntil: ContinuousClock.Instant) {
    guard !isLeaving else { return }
    guard let access, access.remoteClock.now <= validUntil,
      case .lines(let lines) = framer.feed(bytes)
    else { return end() }
    for line in lines where !isLeaving {
      do throws(ControlError) {
        guard try handle(line, for: access) else { return end() }
      } catch {
        refuse(error)
      }
    }
  }

  private func handle(_ line: Data, for access: RemoteAccess) throws(ControlError) -> Bool {
    guard let session, let request = try? JSONDecoder().decode(Request.self, from: line),
      handled.insert(request.method).inserted
    else { return false }
    requestId = request.id
    switch request.method {
    case "register" where session.linkSecret != nil:
      guard let registration: RegistrationRequest = Self.params(line) else { return false }
      return try access.register(registration, from: self, session)
    case "confirm" where session.linkSecret != nil:
      guard let confirmation: RegistrationNonce = Self.params(line),
        try access.confirm(confirmation.nonce, from: self)
      else { return false }
    case "hello" where session.linkSecret == nil:
      guard access.greet(self, session) else { return false }
    default: return false
    }
    cancelTimeout()
    return true
  }

  private static func params<Params: Decodable>(_ line: Data) -> Params? {
    try? JSONDecoder().decode(Arguments<Params>.self, from: line).params
  }

  private func write(_ message: some Encodable) {
    guard let line = try? JSONEncoder().encode(message) else { return }
    channel.send(line + [0x0A])
  }
}

extension RemoteVisitor: ControlChannelOwner {
  nonisolated var queue: DispatchQueue { .main }

  nonisolated func channelDidReceive(_ bytes: Data, validUntil: ContinuousClock.Instant?) {
    guard let validUntil else { return }
    MainActor.assumeIsolated { receive(bytes, validUntil: validUntil) }
  }

  nonisolated func channelDidDeliver() {}

  nonisolated func channelDidClose() {
    MainActor.assumeIsolated { leave() }
  }
}

private struct Request: Decodable {
  let id: Int
  let method: String
}

private struct Arguments<Params: Decodable>: Decodable {
  let params: Params
}

private struct Reply<Result: Encodable>: Encodable {
  let jsonrpc = "2.0"
  let id: Int
  let result: Result
}

private struct Refusal: Encodable {
  struct Reason: Encodable {
    let code: Int
    let message: String

    init(_ error: ControlError) {
      code = error.code
      message = error.message
    }
  }

  let jsonrpc = "2.0"
  let id: Int
  let error: Reason
}
