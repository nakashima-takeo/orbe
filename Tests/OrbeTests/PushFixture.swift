import Foundation
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

final class APNsFake: @unchecked Sendable {
  enum Answer {
    case unreachable
    case status(Int, _ reason: String = "", since: Date? = nil)
  }

  struct Sent {
    let request: URLRequest

    func header(_ name: String) -> String? { request.value(forHTTPHeaderField: name) }

    var body: Data { request.httpBody ?? Data() }

    func message() throws -> PushMessage {
      try JSONDecoder().decode(PushMessage.self, from: body)
    }

    func details(for device: RemoteDevice) throws -> PushDetails {
      let subject = try message().orbe
      return try subject.details.open(from: subject.macId, with: device.pushKey)
    }

    func keyId() throws -> String? {
      let header = try XCTUnwrap(header("authorization")?.dropFirst("bearer ".count))
        .prefix { $0 != "." }
      let padding = String(repeating: "=", count: (4 - header.count % 4) % 4)
      let json = try XCTUnwrap(Data(base64Encoded: String(header) + padding))
      return (try JSONSerialization.jsonObject(with: json) as? [String: String])?["kid"]
    }
  }

  private let lock = NSLock()
  private var requests: [URLRequest] = []
  private var answers: [Answer] = []
  private var gate: AsyncGate?

  var sent: [Sent] { lock.withLock { requests.map(Sent.init) } }

  func willAnswer(_ answers: Answer..., after gate: AsyncGate? = nil) {
    lock.withLock {
      self.answers += answers
      self.gate = gate
    }
  }

  func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
    let (answer, gate) = lock.withLock { () -> (Answer, AsyncGate?) in
      requests.append(request)
      defer { self.gate = nil }
      return (answers.isEmpty ? .status(200) : answers.removeFirst(), self.gate)
    }
    _ = await gate?.wait()
    guard case .status(let status, let reason, let since) = answer, let url = request.url,
      let response = HTTPURLResponse(
        url: url, statusCode: status, httpVersion: "HTTP/2", headerFields: nil)
    else { throw URLError(.notConnectedToInternet) }
    var body: [String: Any] = ["reason": reason]
    if let since { body["timestamp"] = Int(since.timeIntervalSince1970 * 1000) }
    return (status == 200 ? Data() : try JSONSerialization.data(withJSONObject: body), response)
  }
}

@MainActor
final class PushFixture {
  nonisolated static let teamId = "TEAM000000"

  let apple: APNsFake
  let keys: PushKeyStore
  private let session: SessionController
  private let teamId: String?
  private let macId = UUID()
  private let directory: URL
  private(set) var mac: RemoteMac
  private var sender: PushSender

  init(_ session: SessionController, teamId: String? = PushFixture.teamId) throws {
    let directory = TestScratch.caseDir.appendingPathComponent("push", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let apple = APNsFake()
    APNsTransport.makeOverride = { { try await apple.send($0) } }
    let keys = PushKeyStore(directory: directory)
    try keys.importKey(from: PushKeyTests.keyFile())
    let mac = RemoteMac(id: .success(macId), directory: directory)
    sender = PushSender(session: session, access: mac.access, keys: keys, teamId: teamId)
    (self.apple, self.keys, self.mac) = (apple, keys, mac)
    (self.session, self.teamId, self.directory) = (session, teamId, directory)
    sender.start()
  }

  func stop() {
    sender.stop()
    mac.stop()
  }

  func reopen() {
    stop()
    mac = RemoteMac(id: .success(macId), directory: directory)
    sender = PushSender(session: session, access: mac.access, keys: keys, teamId: teamId)
  }

  func start() { sender.start() }

  func register() throws -> RemoteDevice {
    let device = try mac.register()
    try connect(device)
    return device
  }

  func connect(
    _ device: RemoteDevice, token: String = "a1b2c3",
    environment: PushDestination.Environment = .development
  ) throws {
    try mac.signIn(device).accepts("register_push", device.pushDestination(token, environment))
  }

  var push: PushRegistration? { mac.access.devices.first?.push }

  func sent(
    _ count: Int, file: StaticString = #filePath, line: UInt = #line
  ) -> [APNsFake.Sent] {
    pumpMain(
      until: { apple.sent.count >= count }, timeout: 20, "\(count) 件目が送られない", file: file,
      line: line)
    XCTAssertEqual(apple.sent.count, count, file: file, line: line)
    return apple.sent
  }

  func awaitRecord(
    file: StaticString = #filePath, line: UInt = #line, where matches: (PushRegistration) -> Bool
  ) {
    pumpMain(
      until: { push.map(matches) == true }, "送った結果が残らない", file: file, line: line)
  }
}
