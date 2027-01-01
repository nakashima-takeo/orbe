import CryptoKit
import Foundation
import OrbeRemoteClient
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

// 応え方を決められる Mac。相手の要求と、受け取った乱数を記録する。
@MainActor
final class StandInMac {
  enum Answer {
    case result(any Encodable)
    case refusal(Int)
    case hangUp
    case silence
  }

  let key = P256.KeyAgreement.PrivateKey()
  let id = UUID()
  var verbs = ControlServer.deviceVerbNames
  var answers: [String: Answer] = [:]
  var acceptsLinks = true
  private(set) var requests: [String] = []
  private(set) var nonces: [Data] = []
  private(set) var connectionCount = 0
  private let clock = RemoteClock(ManualClock().makeTimers().clock)
  private var secrets: [Data: RegistrationSecret] = [:]
  private let listener: RemoteListener
  private var connections: [Visit] = []

  init() throws {
    listener = try RemoteListener.forTest()
    listener.start(from: RemoteMac.loopbackRange) { descriptor in
      DispatchQueue.main.async { MainActor.assumeIsolated { self.accept(descriptor) } }
    }
  }

  func stop() {
    listener.close()
    hangUp()
  }

  func hangUp() {
    for connection in connections { connection.close() }
    connections = []
  }

  // 止めている間は、受け取った内容の確認を返さない。
  func withholdReceipts(while work: () throws -> Void) rethrows {
    let connections = connections
    for connection in connections { connection.channel.queue.suspend() }
    defer { for connection in connections { connection.channel.queue.resume() } }
    try work()
  }

  func info() -> RegistrationInfo {
    let secret = RegistrationSecret()
    secrets[secret.registrationId] = secret
    return RegistrationInfo(
      macId: id, macName: "偽の Mac", host: RemoteMac.loopback.text, port: listener.port,
      macKey: PeerPublicKey(key.publicKey), secret: secret,
      expiresAt: RemoteTimestamp(RemoteMac.date + 300))
  }

  func registered(macKey: PeerPublicKey) throws -> RegisteredMac {
    let secret = try XCTUnwrap(RegistrationSecret(.remoteNonce(), for: .link))
    secrets[secret.registrationId] = secret
    return RegisteredMac(
      id: id, name: "", host: RemoteMac.loopback.text, port: listener.port,
      macKey: macKey, linkSecret: secret)
  }

  private var endpoint: String {
    RemoteEndpoint.text(host: RemoteMac.loopback.text, port: listener.port)
  }

  var greeting: HelloReply {
    HelloReply(
      macId: id, macName: "偽の Mac", endpoint: endpoint, orbeVersion: "", verbs: verbs,
      now: RemoteTimestamp(RemoteMac.date))
  }

  private func accept(_ descriptor: Int32) {
    connectionCount += 1
    let secrets = secrets
    guard
      let channel = RemoteChannel(
        fd: descriptor, macKey: .file(key),
        expecting: { secrets[$0].map { .anyDevice(registering: $0) } }, clock: clock)
    else { return }
    connections.append(Visit(channel, self))
  }

  fileprivate func didRegister(_ linkSecret: RegistrationSecret) {
    if acceptsLinks { secrets[linkSecret.registrationId] = linkSecret }
  }

  fileprivate func answer(to method: String, _ line: Data) -> Answer {
    requests.append(method)
    if method == "confirm",
      let confirmation = try? JSONDecoder().decode(Arguments<RegistrationNonce>.self, from: line)
    {
      nonces.append(confirmation.params.nonce)
    }
    if let answer = answers[method] { return answer }
    return switch method {
    case "register":
      .result(RegistrationReply(nonce: .remoteNonce(), macId: id, endpoint: endpoint))
    case "confirm", "hello": .result(greeting)
    case "watch_state": .result(RemoteState(workspaces: [], tabs: [], requests: []))
    default: .result([String: String]())
    }
  }
}

@MainActor
private final class Visit {
  private struct Request: Decodable {
    let id: Int
    let method: String
  }

  private struct Reply: Encodable {
    let id: Int
    var result: AnyEncodable?
    var error: Refusal?
  }

  private struct Refusal: Encodable {
    let code: Int
    let message = ""
  }

  private struct AnyEncodable: Encodable {
    let value: any Encodable

    func encode(to encoder: any Encoder) throws { try value.encode(to: encoder) }
  }

  let channel: RemoteChannel
  private weak var mac: StandInMac?
  private var framer = LineFramer(maxLineBytes: 1 << 20)

  init(_ channel: RemoteChannel, _ mac: StandInMac) {
    self.channel = channel
    self.mac = mac
    channel.start { session in
      if let linkSecret = session?.linkSecret { self.mac?.didRegister(linkSecret) }
      channel.open(for: self)
    }
  }

  func close() { channel.close() }

  private func receive(_ bytes: Data) {
    guard case .lines(let lines) = framer.feed(bytes) else { return channel.close() }
    for line in lines {
      guard let mac, let request = try? JSONDecoder().decode(Request.self, from: line) else {
        return
      }
      var reply = Reply(id: request.id)
      switch mac.answer(to: request.method, line) {
      case .result(let value): reply.result = AnyEncodable(value: value)
      case .refusal(let code): reply.error = Refusal(code: code)
      case .hangUp: return channel.close()
      case .silence: continue
      }
      guard let text = try? JSONEncoder().encode(reply) else { return }
      channel.send(text + [0x0A])
    }
  }
}

extension Visit: ControlChannelOwner {
  nonisolated var queue: DispatchQueue { .main }

  nonisolated func channelDidReceive(_ bytes: Data, validUntil _: ContinuousClock.Instant?) {
    MainActor.assumeIsolated { receive(bytes) }
  }

  nonisolated func channelDidDeliver() {}
  nonisolated func channelDidClose() {}
}

private struct Arguments<Params: Decodable>: Decodable {
  let params: Params
}
