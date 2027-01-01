import CryptoKit
import XCTest

@testable import OrbeRemoteWire

final class SecureChannelTests: OrbeTestCase {
  private func content(_ count: Int, seed: UInt64 = 1) -> Data {
    var random = SplitMix(seed: seed)
    return Data((0..<count).map { _ in UInt8(random.next(below: 256)) })
  }

  private func sent(_ contents: String..., from channel: SecureChannel) throws -> [Data] {
    for content in contents { try channel.send(Data(content.utf8)) }
    return channel.takeRecords()
  }

  func testContentsArriveInOrderHoweverTheBytesAreSplit() throws {
    let pair = try SecurePair()
    let first = content(70_000)
    let second = content(3, seed: 2)
    try pair.device.send(first)
    try pair.device.send(second)
    var received = Data()
    for byte in pair.device.takeOutput() { received += try pair.mac.contents(of: Data([byte])) }
    received += try pair.exchange()
    XCTAssertEqual(received, first + second)
  }

  func testTheBytesInTransitDoNotShowTheContent() throws {
    let pair = try SecurePair()
    let content = Data("do not show".utf8)
    try pair.device.send(content)
    let first = pair.device.takeOutput()
    XCTAssertNil(first.range(of: content))
    XCTAssertEqual(try pair.mac.contents(of: first), content)
    try pair.exchange()
    try pair.device.send(content)
    XCTAssertNotEqual(pair.device.takeOutput(), first)
  }

  func testAnyChangedBitEndsTheConnection() throws {
    let length = try sent("a", from: SecurePair().device)[0].count
    for position in 0..<length * 8 where position >= 16 {
      let pair = try SecurePair()
      var record = try sent("a", from: pair.device)[0]
      record[position / 8] ^= 1 << (position % 8)
      assertFails(.rejected, "\(position)") { try pair.mac.contents(of: record) }
    }
  }

  func testRecordsOutOfTheirOrderOrPlaceEndTheConnection() throws {
    typealias Change = (_ records: [Data], _ pair: SecurePair, _ other: SecurePair) throws -> Data
    let changes: [(name: String, change: Change)] = [
      ("並べ替え", { records, _, _ in records[1] + records[0] }),
      ("抜き取り", { records, _, _ in records[1] }),
      ("再送", { records, _, _ in records[0] + records[0] }),
      ("送り返し", { _, pair, _ in try self.sent("a", from: pair.mac)[0] }),
      ("別の接続", { _, _, other in try self.sent("a", from: other.device)[0] }),
    ]
    let (macKey, deviceKey) = (P256.KeyAgreement.PrivateKey(), P256.KeyAgreement.PrivateKey())
    let secret = RegistrationSecret()
    let connect = { try SecurePair(secret: secret, macKey: macKey, deviceKey: deviceKey) }
    for (name, change) in changes {
      let pair = try connect()
      let changed = try change(sent("a", "b", from: pair.device), pair, connect())
      assertFails(.rejected, name) { try pair.mac.contents(of: changed) }
    }
    let pair = try connect()
    let records = try sent("a", "b", from: pair.device)
    XCTAssertEqual(try pair.mac.contents(of: records.reduce(Data(), +)), Data("ab".utf8))
  }

  func testATruncatedRecordIsNeverReadAndTheSenderNotices() throws {
    let pair = try SecurePair()
    let record = try sent("a", from: pair.device)[0]
    XCTAssertEqual(try pair.mac.contents(of: record.dropLast()), Data())
    XCTAssertFalse(pair.device.isDelivered)
    pair.clock.advance(10)
    assertFails(.timedOut) { try pair.device.advance() }
  }

  func testAFailedConnectionStaysFailed() throws {
    let pair = try SecurePair()
    let records = try sent("a", "b", from: pair.device)
    try pair.mac.send(Data("c".utf8))
    assertFails(.rejected) { try pair.mac.contents(of: records[1]) }
    XCTAssertTrue(pair.mac.takeOutput().isEmpty)
    assertFails(.rejected) { try pair.mac.contents(of: records[0]) }
    assertFails(.rejected) { try pair.mac.send(Data("d".utf8)) }
    assertFails(.rejected) { try pair.mac.advance() }
    XCTAssertTrue(pair.mac.takeOutput().isEmpty)
  }

  func testARecordOutsideTheFormatEndsTheConnection() throws {
    let device = try RawDevice()
    XCTAssertEqual(try device.mac.contents(of: device.record([0, 7, 8])), Data([7, 8]))
    XCTAssertEqual(try device.mac.contents(of: device.record([0])), Data())
    for plaintext: [UInt8] in [[3], [255], [3, 1], [1, 0], [2, 0], []] {
      let device = try RawDevice()
      assertFails(.rejected, "\(plaintext)") {
        try device.mac.contents(of: device.record(plaintext))
      }
    }
  }

  func testAReceiptNobodyAskedForEndsTheConnection() throws {
    let device = try RawDevice()
    XCTAssertEqual(try device.mac.contents(of: device.record([2])), Data())
    assertFails(.rejected) { try device.mac.contents(of: device.record([2])) }
  }

  func testASecondRequestBeforeTheReceiptIsTakenEndsTheConnection() throws {
    let device = try RawDevice()
    for _ in 0..<3 {
      XCTAssertEqual(try device.mac.contents(of: device.record([1])), Data())
      XCTAssertFalse(device.mac.takeOutput().isEmpty)
    }
    XCTAssertEqual(try device.mac.contents(of: device.record([1])), Data())
    assertFails(.rejected) { try device.mac.contents(of: device.record([1])) }
  }

  func testCallsFromManyThreadsNeverShareANumber() throws {
    let queue = DispatchQueue(label: "secure-channel-test")
    let pair = try queue.sync { try SecurePair(queue: queue) }
    let sent = LockedBox(Data())
    DispatchQueue.concurrentPerform(iterations: 300) { index in
      queue.sync {
        if index.isMultiple(of: 3) {
          try? pair.device.advance()
        } else {
          try? pair.device.send(Data("\(index)\n".utf8))
        }
        let output = pair.device.takeOutput()
        sent.mutate { $0 += output }
      }
    }
    let received = try queue.sync { try pair.mac.contents(of: sent.get()) }
    let lines = try XCTUnwrap(String(bytes: received, encoding: .utf8)).split(separator: "\n")
    XCTAssertEqual(
      Set(lines), Set((0..<300).filter { !$0.isMultiple(of: 3) }.map { Substring("\($0)") }))
    XCTAssertEqual(lines.count, 200)
  }

  func testUnconfirmedContentStopsAt64KiBAndTheRestFollowsTheReceipts() throws {
    let pair = try SecurePair()
    let content = content(300_000)
    try pair.device.send(content)
    let first = pair.device.takeOutput()
    XCTAssertEqual(try pair.mac.contents(of: first), content.prefix(64 << 10))
    XCTAssertTrue(pair.device.takeOutput().isEmpty)
    XCTAssertFalse(pair.device.isDelivered)
    XCTAssertEqual(try pair.exchange(), content.dropFirst(64 << 10))
    XCTAssertTrue(pair.device.isDelivered)
  }

  func testBothSidesFullOfContentStillConfirmEachOther() throws {
    let pair = try SecurePair()
    let size = 1 << 20
    try pair.device.send(content(size))
    try pair.mac.send(content(size, seed: 2))
    XCTAssertEqual(try pair.exchange().count, 2 * size)
    XCTAssertTrue(pair.device.isDelivered && pair.mac.isDelivered)
  }

  func testContentWaitingBeyond8MiBEndsTheConnection() throws {
    let pair = try SecurePair()
    try pair.device.send(Data(count: 64 << 10 + 8 << 20))
    assertFails(.tooMuchWaiting) { try pair.device.send(Data(count: 1)) }
  }

  func testNeitherSideGoesPastTheRecordLimit() throws {
    var sender = NoiseSymmetricState(protocolName: "", prologue: Data()).split()
    var receiver = NoiseSymmetricState(protocolName: "", prologue: Data()).split()
    for _ in 0..<1 << 20 {
      let record = try sender.initiator.encrypt(Data([2]), authenticating: Data())
      _ = try receiver.initiator.decrypt(record, authenticating: Data())
    }
    assertFails(.recordLimitReached) {
      try sender.initiator.encrypt(Data([2]), authenticating: Data())
    }
    assertFails(.recordLimitReached) {
      try receiver.initiator.decrypt(Data(count: 17), authenticating: Data())
    }
  }

  func testMixedRecordsOfBothSidesKeepTheirOrder() throws {
    for seed in 1...20 as ClosedRange<UInt64> {
      var random = SplitMix(seed: seed)
      let pair = try SecurePair(settled: false)
      var transit = (toMac: Data(), toDevice: Data())
      var expected = (toMac: Data(), toDevice: Data())
      var received = (toMac: Data(), toDevice: Data())
      let deliver = { (queue: inout Data, channel: SecureChannel, length: Int) -> Data in
        let bytes = Data(queue.prefix(length))
        queue = Data(queue.dropFirst(length))
        return try channel.contents(of: bytes)
      }
      for step in 0..<400 {
        let bytes = content(random.next(below: 3000), seed: UInt64(step))
        switch random.next(below: 6) {
        case 0:
          try pair.device.send(bytes)
          expected.toMac += bytes
        case 1:
          try pair.mac.send(bytes)
          expected.toDevice += bytes
        case 2:
          pair.clock.advance(0.2)
          try pair.device.advance()
          try pair.mac.advance()
        default: break
        }
        transit.toMac += pair.device.takeOutput()
        transit.toDevice += pair.mac.takeOutput()
        let length = step.isMultiple(of: 7) ? .max : random.next(below: 4000)
        received.toMac += try deliver(&transit.toMac, pair.mac, length)
        received.toDevice += try deliver(&transit.toDevice, pair.device, length)
      }
      while !transit.toMac.isEmpty || !transit.toDevice.isEmpty {
        received.toMac += try deliver(&transit.toMac, pair.mac, .max)
        received.toDevice += try deliver(&transit.toDevice, pair.device, .max)
        transit.toMac += pair.device.takeOutput()
        transit.toDevice += pair.mac.takeOutput()
      }
      XCTAssertEqual(received.toMac, expected.toMac, "seed \(seed)")
      XCTAssertEqual(received.toDevice, expected.toDevice, "seed \(seed)")
    }
  }
}
