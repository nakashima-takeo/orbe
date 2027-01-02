import CryptoKit
import Foundation
import OrbeRemoteWire
import XCTest

@testable import Orbe

struct RemoteDevice {
  var name = "iPhone"
  let key = P256.KeyAgreement.PrivateKey()
  let pushKey = P256.KeyAgreement.PrivateKey()
  var info: RegistrationInfo?
  var linkSecret: RegistrationSecret?

  var publicKey: Data { key.publicKey.compressedRepresentation }

  func pushDestination(
    _ token: String = "a1b2c3", _ environment: PushDestination.Environment = .development
  ) -> PushDestination {
    PushDestination(
      token: token, environment: environment,
      encryptionKey: pushKey.publicKey.compressedRepresentation)
  }
}

final class RemoteWire: WireClient {
  private let handshake: DeviceHandshake
  private let clock: RemoteClock
  private var channel: SecureChannel?
  private(set) var failure: (any Error)?
  // 止めている間は、受け取った本文の確認を返さない。
  var holdsReceipts = false {
    didSet { if !holdsReceipts, let channel { transmit(channel.takeOutput()) } }
  }

  init(fd: Int32, handshake: DeviceHandshake, clock: RemoteClock) {
    self.handshake = handshake
    self.clock = clock
    super.init(fd: fd)
    transmit(handshake.takeOutput())
  }

  func secure(file: StaticString = #filePath, line: UInt = #line) throws -> SecureSession {
    _ = receive(until: { channel != nil })
    return try XCTUnwrap(channel?.session, "鍵交換が終わらない", file: file, line: line)
  }

  // 暗号化した要求を、送らずに取り出す。
  func sealed(_ method: String, _ params: some Encodable = [String: String]()) throws -> Data {
    let params = try JSONSerialization.jsonObject(with: JSONEncoder().encode(params))
    let line = try JSONSerialization.data(
      withJSONObject: ["id": 1, "method": method, "params": params])
    try XCTUnwrap(channel).send(line + [0x0A])
    return try XCTUnwrap(channel).takeOutput()
  }

  // 受け取りの確認の時刻が来ていれば求め、返った後、相手の側も済むまで、届いた確認に応える。
  func exchange(
    until isPeerDone: () -> Bool, file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let channel = try XCTUnwrap(channel, file: file, line: line)
    try channel.advance()
    transmit(channel.takeOutput())
    let next = clock.now + .seconds(5)
    XCTAssertEqual(
      receive(until: { channel.deadline <= next && isPeerDone() }), .done, "確認が返らない",
      file: file, line: line)
  }

  override func sendRaw(_ bytes: Data, file: StaticString = #filePath, line: UInt = #line) {
    do {
      let channel = try XCTUnwrap(channel, "鍵交換の前に送った", file: file, line: line)
      try channel.send(bytes)
      transmit(channel.takeOutput(), file: file, line: line)
    } catch {
      XCTFail("\(error)", file: file, line: line)
    }
  }

  override func receive(_ bytes: ArraySlice<UInt8>) {
    guard failure == nil else { return }
    do {
      if let channel {
        channel.append(Data(bytes))
      } else {
        channel = try handshake.receive(Data(bytes))
      }
      guard let channel else { return }
      while let content = try channel.next() { super.receive(Array(content.bytes)[...]) }
      if !holdsReceipts { transmit(channel.takeOutput()) }
    } catch {
      failure = error
    }
  }
}

extension WireClient {
  func send(_ method: String, _ request: some Encodable, id: Int = 1) throws {
    let params = try JSONSerialization.jsonObject(with: JSONEncoder().encode(request))
    send(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
  }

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
    to method: String, _ request: some Encodable = [String: String](),
    file: StaticString = #filePath, line: UInt = #line
  ) throws -> Reply {
    try result(of: call(method, request, file: file, line: line), file: file, line: line)
  }

  func nextReply<Reply: Decodable>(
    file: StaticString = #filePath, line: UInt = #line
  ) throws -> Reply {
    try result(
      of: XCTUnwrap(nextResponse(file: file, line: line), file: file, line: line), file: file,
      line: line)
  }

  private func result<Reply: Decodable>(
    of response: [String: Any], file: StaticString, line: UInt
  ) throws -> Reply {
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
    try send(method, request)
    isRefused(with: code, message, file: file, line: line)
  }

  func isRefused(
    with code: Int, _ message: String = "", file: StaticString = #filePath, line: UInt = #line
  ) {
    let error = nextResponse(file: file, line: line)?["error"] as? [String: Any]
    XCTAssertEqual(error?["code"] as? Int, code, message, file: file, line: line)
  }
}
