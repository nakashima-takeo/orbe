import CryptoKit
import Darwin
import Foundation
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class FakeTailnetAddressMonitor: TailnetAddressMonitoring {
  private(set) var address: TailnetAddress?
  private(set) var isWatching = false
  private var current: TailnetAddress?
  private var onChange: () -> Void = {}

  init(_ address: TailnetAddress?) { current = address }

  func start(onChange: @escaping () -> Void) {
    self.onChange = onChange
    isWatching = true
    address = current
  }

  func stop() {
    isWatching = false
    address = nil
  }

  func change(to address: TailnetAddress?) {
    current = address
    guard isWatching else { return }
    self.address = address
    onChange()
  }
}

@MainActor
final class RemoteMac {
  static let loopback = TailnetAddress(in6addr_loopback)
  nonisolated static let loopbackRange = TailnetAddress.Range(
    prefix: Array(repeating: 0, count: 15) + [1])
  static let date = Date(timeIntervalSince1970: 1_798_693_950.123)

  let server: ControlServer
  let target = FakeControlTarget()
  let clock = ManualClock()
  let monitor = FakeTailnetAddressMonitor(RemoteMac.loopback)
  let file: RemoteAccessFile
  let access: RemoteAccess
  private var clients: [WireClient] = []

  init(
    id: Result<UUID, POSIXError> = .success(UUID()), directory: URL = TestScratch.caseDir,
    peers: TailnetAddress.Range = RemoteMac.loopbackRange,
    server: ControlServer = ControlServer(stateDir: nil)
  ) {
    self.server = server
    file = RemoteAccessFile(directory: directory)
    access = RemoteAccess(
      server: server, file: file, identity: MacIdentity(id: id, name: { "書斎の Mac" }),
      monitor: monitor, peers: peers, clock: clock.makeTimers().clock, date: { Self.date })
    server.connect(target)
    access.start()
  }

  func stop() {
    clients.forEach { $0.teardown() }
    access.stop()
    server.stop()
  }

  var port: UInt16? {
    guard case .listening(let port) = access.status else { return nil }
    return port
  }

  func dial(file: StaticString = #filePath, line: UInt = #line) throws -> WireClient {
    let port = try XCTUnwrap(port, "待ち受けていない: \(access.status)", file: file, line: line)
    let client = WireClient(fd: try TCP.connect(to: "::1", port: port))
    clients.append(client)
    return client
  }

  func offer(file: StaticString = #filePath, line: UInt = #line) throws -> RegistrationInfo {
    access.offerRegistration()
    return try XCTUnwrap(access.registrationInfo, file: file, line: line)
  }

  func register(_ device: RemoteDevice = RemoteDevice()) throws -> RemoteDevice {
    var device = device
    device.info = try offer()
    let wire = try dial()
    try wire.accepts("register", device.registration())
    hangUp(wire)
    return device
  }

  private func hangUp(_ client: WireClient) {
    let rest = connectionCount - 1
    client.teardown()
    pumpMain(until: { connectionCount == rest }, "切った接続が残る")
  }

  var connectionCount: Int { server.queue.sync { server.connections.count } }

  func signIn(_ device: RemoteDevice) throws -> WireClient {
    let wire = try dial()
    try device.signIn(on: wire)
    return wire
  }
}

struct RemoteDevice {
  var name = "iPhone"
  let key = P256.Signing.PrivateKey()
  let pushKey = P256.KeyAgreement.PrivateKey()
  var info: RegistrationInfo?

  var publicKey: Data { key.publicKey.compressedRepresentation }

  func pushDestination(
    _ token: String = "a1b2c3", _ environment: PushDestination.Environment = .development
  ) -> PushDestination {
    PushDestination(
      token: token, environment: environment,
      encryptionKey: pushKey.publicKey.compressedRepresentation)
  }

  func registration() throws -> RegistrationRequest {
    RegistrationRequest(name: name, deviceKey: publicKey, for: try XCTUnwrap(info))
  }

  @discardableResult
  func signIn(
    on wire: WireClient, file: StaticString = #filePath, line: UInt = #line
  ) throws -> AuthenticateReply {
    let challenge = try greet(on: wire, file: file, line: line).challenge
    return try wire.reply(
      to: "authenticate", AuthenticateRequest(signature: sign(challenge)), file: file, line: line)
  }

  func greet(
    on wire: WireClient, file: StaticString = #filePath, line: UInt = #line
  ) throws -> (challenge: SessionChallenge, macSignature: Data) {
    let info = try XCTUnwrap(info, file: file, line: line)
    let hello = HelloRequest(deviceKey: publicKey, deviceNonce: .remoteNonce())
    let reply: HelloReply = try wire.reply(to: "hello", hello, file: file, line: line)
    let host = try XCTUnwrap(TailnetAddress(info.host), file: file, line: line)
    let challenge = SessionChallenge(
      macId: info.macId, macKey: info.macKey, hostAddress: host.data, deviceKey: publicKey,
      deviceNonce: hello.deviceNonce, macNonce: reply.macNonce)
    XCTAssertTrue(
      challenge.isValid(reply.signature, by: .mac), "Mac の署名", file: file, line: line)
    return (challenge, reply.signature)
  }

  func sign(
    _ challenge: SessionChallenge, as side: SessionChallenge.Side = .device
  ) throws -> Data {
    try key.signature(for: challenge.message(signedBy: side)).rawRepresentation
  }
}

extension RemoteRequestLog.Progress {
  static func observing(
    save: @escaping @MainActor (Reply) -> Void = { _ in },
    setTitle: @escaping @MainActor (String) -> Void = { _ in },
    confirmStart: @escaping @MainActor () -> Void = {}
  ) -> Self { Self(save: save, setTitle: setTitle, confirmStart: confirmStart) }
}

extension WireClient {
  func call(
    _ method: String, _ request: some Encodable, file: StaticString = #filePath, line: UInt = #line
  ) throws -> [String: Any] {
    let params = try JSONSerialization.jsonObject(with: JSONEncoder().encode(request))
    return try XCTUnwrap(
      self.request(
        id: 1, method: method, params: XCTUnwrap(params as? [String: Any]), file: file, line: line),
      file: file, line: line)
  }

  func call(
    _ method: String, file: StaticString = #filePath, line: UInt = #line
  ) throws -> [String: Any] {
    try call(method, [String: String](), file: file, line: line)
  }

  func reply<Reply: Decodable>(
    to method: String, _ request: some Encodable, file: StaticString = #filePath,
    line: UInt = #line
  ) throws -> Reply {
    let response = try call(method, request, file: file, line: line)
    let result = try XCTUnwrap(response["result"], "\(response)", file: file, line: line)
    return try JSONDecoder().decode(
      Reply.self, from: JSONSerialization.data(withJSONObject: result))
  }

  func accepts(
    _ method: String, _ request: some Encodable = [String: String](),
    file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let response = try call(method, request, file: file, line: line)
    XCTAssertNotNil(response["result"], "\(response)", file: file, line: line)
  }

  func refuses(
    _ method: String, _ request: some Encodable = [String: String](), with code: Int,
    _ message: String = "", file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let response = try call(method, request, file: file, line: line)
    XCTAssertEqual(
      (response["error"] as? [String: Any])?["code"] as? Int, code, message, file: file, line: line)
  }
}

enum TCP {
  static func connect(to host: String, port: UInt16) throws -> Int32 {
    var hints = addrinfo()
    hints.ai_flags = AI_NUMERICHOST
    hints.ai_socktype = SOCK_STREAM
    var found: UnsafeMutablePointer<addrinfo>?
    let status = getaddrinfo(host, "\(port)", &hints, &found)
    let address = try XCTUnwrap(found?.pointee, "getaddrinfo: \(status)")
    defer { freeaddrinfo(found) }
    let descriptor = socket(address.ai_family, address.ai_socktype, 0)
    guard descriptor >= 0,
      Darwin.connect(descriptor, address.ai_addr, address.ai_addrlen) == 0
    else {
      let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      if descriptor >= 0 { close(descriptor) }
      throw error
    }
    return descriptor
  }

  static func isRefused(host: String = "::1", port: UInt16) -> Bool {
    do {
      close(try connect(to: host, port: port))
      return false
    } catch {
      return (error as? POSIXError)?.code == .ECONNREFUSED
    }
  }
}
