import CryptoKit
import Foundation
import XCTest

@testable import OrbeRemoteWire

enum TestVectors {
  static func load<Value: Decodable>(_ name: String) throws -> Value {
    let folder = try XCTUnwrap(Bundle.module.resourceURL).appendingPathComponent("Fixtures")
    return try JSONDecoder().decode(
      Value.self, from: Data(contentsOf: folder.appendingPathComponent(name)))
  }
}

struct Hex: Decodable {
  let data: Data

  init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()
    let digits = Array(try container.decode(String.self))
    let bytes = stride(from: 0, to: digits.count, by: 2).map { index in
      UInt8(String(digits[index..<min(index + 2, digits.count)]), radix: 16)
    }
    guard digits.count.isMultiple(of: 2), !bytes.contains(nil) else {
      throw DecodingError.dataCorruptedError(in: container, debugDescription: "not hex")
    }
    data = Data(bytes.compactMap { $0 })
  }
}

final class ChannelClock {
  private(set) var now = ContinuousClock.now

  func advance(_ seconds: Double) { now += .seconds(seconds) }
}

final class SecurePair {
  let clock: ChannelClock
  let device: SecureChannel
  let mac: SecureChannel

  init(
    secret: RegistrationSecret = RegistrationSecret(),
    macKey: P256.KeyAgreement.PrivateKey = P256.KeyAgreement.PrivateKey(),
    deviceKey: P256.KeyAgreement.PrivateKey = P256.KeyAgreement.PrivateKey(),
    clock: ChannelClock = ChannelClock(), queue: DispatchQueue = .main, settled: Bool = true
  ) throws {
    self.clock = clock
    let device = try DeviceHandshake(
      deviceKey: deviceKey, macKey: PeerPublicKey(macKey.publicKey), secret: secret,
      queue: queue, now: { clock.now })
    let mac = MacHandshake(
      macKey: macKey, expecting: { _ in secret.expecting(deviceKey) }, queue: queue,
      now: { clock.now })
    XCTAssertNil(try mac.receive(device.takeOutput()))
    self.device = try XCTUnwrap(device.receive(mac.takeOutput()))
    self.mac = try XCTUnwrap(mac.receive(self.device.takeOutput()))
    if settled { XCTAssertEqual(try exchange().count, 0) }
  }

  @discardableResult
  func exchange() throws -> Data {
    var received = Data()
    while true {
      let toMac = device.takeOutput()
      let toDevice = mac.takeOutput()
      guard !toMac.isEmpty || !toDevice.isEmpty else { return received }
      received += try mac.contents(of: toMac)
      received += try device.contents(of: toDevice)
    }
  }
}

extension RegistrationSecret {
  func expecting(_ deviceKey: P256.KeyAgreement.PrivateKey) -> ExpectedPeer {
    switch use {
    case .registration: .anyDevice(registering: self)
    case .link: .device(PeerPublicKey(deviceKey.publicKey), linkSecret: self)
    }
  }
}

extension SecureChannel {
  func contents(of received: Data) throws -> Data {
    append(received)
    var contents = Data()
    while let content = try next() { contents += content.bytes }
    return contents
  }

  func takeRecords() -> [Data] {
    var rest = takeOutput()
    var records: [Data] = []
    while !rest.isEmpty {
      let length = 2 + Int(rest[rest.startIndex]) << 8 + Int(rest[rest.startIndex + 1])
      records.append(Data(rest.prefix(length)))
      rest = Data(rest.dropFirst(length))
    }
    return records
  }
}

final class RawDevice {
  let mac: SecureChannel
  private var finished: NoiseInitiator<NoiseP256>.Finished

  init(clock: ChannelClock = ChannelClock()) throws {
    let macKey = P256.KeyAgreement.PrivateKey()
    let secret = RegistrationSecret()
    let handshake = MacHandshake(
      macKey: macKey, expecting: { _ in .anyDevice(registering: secret) }, queue: .main,
      now: { clock.now })
    let initiator = try NoiseInitiator<NoiseP256>(
      prologue: Data("orbe-remote-1\0".utf8) + secret.registrationId,
      responderKey: macKey.publicKey, presharedKey: secret.presharedKey,
      ephemeralKey: P256.KeyAgreement.PrivateKey())
    _ = try handshake.receive(secret.registrationId + initiator.message.withLength)
    finished = try initiator.finish(
      reading: Data(handshake.takeOutput().dropFirst(2)), staticKey: P256.KeyAgreement.PrivateKey())
    let last = finished.message.withLength
    mac = try XCTUnwrap(handshake.receive(last))
  }

  func record(_ plaintext: [UInt8]) throws -> Data {
    try finished.keys.initiator.encrypt(Data(plaintext), authenticating: Data()).withLength
  }
}

func assertFails<Value>(
  _ expected: SecureChannelFailure, _ message: String = "", file: StaticString = #filePath,
  line: UInt = #line, _ work: () throws -> Value
) {
  XCTAssertThrowsError(try work(), message, file: file, line: line) {
    XCTAssertEqual($0 as? SecureChannelFailure, expected, message, file: file, line: line)
  }
}
