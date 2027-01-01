import CryptoKit
import XCTest

@testable import OrbeRemoteWire

private struct ClaimedKey: DiffieHellmanKeyAgreement {
  let publicKey: P256.KeyAgreement.PublicKey
  let actual = P256.KeyAgreement.PrivateKey()

  func sharedSecretFromKeyAgreement(
    with publicKeyShare: P256.KeyAgreement.PublicKey
  ) throws -> SharedSecret {
    try actual.sharedSecretFromKeyAgreement(with: publicKeyShare)
  }
}

private struct UnusableKey: DiffieHellmanKeyAgreement {
  let publicKey = P256.KeyAgreement.PrivateKey().publicKey

  func sharedSecretFromKeyAgreement(
    with publicKeyShare: P256.KeyAgreement.PublicKey
  ) throws -> SharedSecret {
    throw CocoaError(.fileReadNoPermission)
  }
}

final class SecureHandshakeTests: OrbeTestCase {
  private let macKey = P256.KeyAgreement.PrivateKey()
  private let deviceKey = P256.KeyAgreement.PrivateKey()
  private let secret = RegistrationSecret()
  private let clock = ChannelClock()

  private func device(
    to macKey: P256.KeyAgreement.PublicKey? = nil
  ) throws -> DeviceHandshake {
    try DeviceHandshake(
      deviceKey: deviceKey, macKey: PeerPublicKey(macKey ?? self.macKey.publicKey),
      secret: secret, queue: .main, now: { self.clock.now })
  }

  private func mac(expecting peer: ExpectedPeer? = nil) -> MacHandshake {
    makeMac(macKey, expecting: peer ?? .anyDevice(registering: secret))
  }

  private func makeMac<Key: DiffieHellmanKeyAgreement>(
    _ key: Key, expecting peer: ExpectedPeer?
  ) -> MacHandshake where Key.PublicKey == P256.KeyAgreement.PublicKey {
    MacHandshake(
      macKey: key, expecting: { _ in peer }, queue: .main, now: { self.clock.now })
  }

  private func connect<DeviceKey: DiffieHellmanKeyAgreement, MacKey: DiffieHellmanKeyAgreement>(
    _ deviceKey: DeviceKey, _ macKey: MacKey
  ) throws -> (device: SecureChannel, mac: SecureChannel)
  where
    DeviceKey.PublicKey == P256.KeyAgreement.PublicKey,
    MacKey.PublicKey == P256.KeyAgreement.PublicKey
  {
    let device = try DeviceHandshake(
      deviceKey: deviceKey, macKey: PeerPublicKey(macKey.publicKey), secret: secret,
      queue: .main, now: { self.clock.now })
    let mac = makeMac(macKey, expecting: .anyDevice(registering: secret))
    _ = try mac.receive(device.takeOutput())
    let answered = try device.receive(mac.takeOutput())
    let onDevice = try XCTUnwrap(answered)
    return (onDevice, try XCTUnwrap(mac.receive(onDevice.takeOutput())))
  }

  func testBothSidesSeeTheSameConnection() throws {
    let pair = try SecurePair(secret: secret, macKey: macKey, deviceKey: deviceKey)
    let (device, mac) = (pair.device.session, pair.mac.session)
    XCTAssertEqual(device.handshakeHash, mac.handshakeHash)
    XCTAssertEqual(device.registrationId, secret.registrationId)
    XCTAssertEqual(mac.registrationId, secret.registrationId)
    XCTAssertEqual(device.peerKey, PeerPublicKey(macKey.publicKey))
    XCTAssertEqual(mac.peerKey, PeerPublicKey(deviceKey.publicKey))
  }

  func testOnlyAConnectionWithARegistrationSecretMakesALinkSecret() throws {
    let registering = try SecurePair(secret: secret, macKey: macKey, deviceKey: deviceKey)
    let linkSecret = try XCTUnwrap(registering.device.session.linkSecret)
    XCTAssertEqual(linkSecret, registering.mac.session.linkSecret)
    XCTAssertEqual(linkSecret.use, .link)
    XCTAssertNotEqual(linkSecret.registrationId, secret.registrationId)

    let linked = try SecurePair(secret: linkSecret, macKey: macKey, deviceKey: deviceKey)
    XCTAssertNil(linked.device.session.linkSecret)
    XCTAssertNil(linked.mac.session.linkSecret)
  }

  func testStaticKeysInTheSecureEnclaveConnect() throws {
    try XCTSkipUnless(SecureEnclave.isAvailable, "Secure Enclave の無い Mac")
    let deviceKey = try SecureEnclave.P256.KeyAgreement.PrivateKey()
    let channels = try connect(deviceKey, try SecureEnclave.P256.KeyAgreement.PrivateKey())
    XCTAssertEqual(channels.mac.session.peerKey, PeerPublicKey(deviceKey.publicKey))
    XCTAssertEqual(channels.device.session.handshakeHash, channels.mac.session.handshakeHash)
  }

  func testAStaticKeyThatCannotBeUsedIsNotThePeersFault() throws {
    assertFails(.ownKeyUnusable) { try self.connect(UnusableKey(), self.macKey) }
    assertFails(.ownKeyUnusable) { try self.connect(self.deviceKey, UnusableKey()) }
  }

  func testTheFirstRequestMayFollowTheLastMessageWithoutAnInterval() throws {
    let (device, mac) = (try device(), mac())
    let startedAt = clock.now
    XCTAssertNil(try mac.receive(device.takeOutput()))
    let onDevice = try XCTUnwrap(device.receive(mac.takeOutput()))
    try onDevice.send(Data("hello".utf8))
    clock.advance(9)
    let onMac = try XCTUnwrap(mac.receive(onDevice.takeOutput()))
    let content = try XCTUnwrap(onMac.next())
    XCTAssertEqual(content.bytes, Data("hello".utf8))
    XCTAssertEqual(content.validUntil, startedAt + .seconds(20))
  }

  func testAHandshakeArrivingByteByByteIsTheSame() throws {
    let (device, mac) = (try device(), mac())
    for byte in device.takeOutput() { XCTAssertNil(try mac.receive(Data([byte]))) }
    var onDevice: SecureChannel?
    for byte in mac.takeOutput() {
      XCTAssertNil(onDevice)
      onDevice = try device.receive(Data([byte]))
    }
    let sent = try XCTUnwrap(onDevice).takeRecords()[0]
    for byte in sent.dropLast() { XCTAssertNil(try mac.receive(Data([byte]))) }
    XCTAssertNotNil(try mac.receive(sent.suffix(1)))
  }

  func testAnUnknownRegistrationGetsNoAnswer() throws {
    let mac = makeMac(macKey, expecting: nil)
    let sent = try device().takeOutput()
    XCTAssertNil(try mac.receive(sent.prefix(15)))
    assertFails(.unknownRegistration) { try mac.receive(sent.dropFirst(15)) }
    XCTAssertTrue(mac.takeOutput().isEmpty)
    assertFails(.rejected) { try mac.receive(sent) }

    let other = self.mac(expecting: .anyDevice(registering: RegistrationSecret()))
    assertFails(.unknownRegistration, "名乗られた番号のものではない合言葉") { try other.receive(sent) }
  }

  func testOnlyTheRegisteredDeviceFinishesWithALinkSecret() throws {
    let linkSecret = try XCTUnwrap(RegistrationSecret(Data.remoteNonce(), for: .link))
    for (registered, isExpected) in [(deviceKey, true), (P256.KeyAgreement.PrivateKey(), false)] {
      let device = try DeviceHandshake(
        deviceKey: deviceKey, macKey: PeerPublicKey(macKey.publicKey), secret: linkSecret,
        queue: .main, now: { self.clock.now })
      let mac = mac(
        expecting: .device(PeerPublicKey(registered.publicKey), linkSecret: linkSecret))
      XCTAssertNil(try mac.receive(device.takeOutput()))
      let last = try XCTUnwrap(device.receive(mac.takeOutput())).takeOutput()
      if isExpected {
        XCTAssertNotNil(try mac.receive(last))
      } else {
        assertFails(.rejected) { try mac.receive(last) }
      }
    }
  }

  func testAFailedHandshakeGivesNothingToSend() throws {
    let unanswered = try device()
    assertFails(.rejected) { try unanswered.receive(Data([0, 0])) }
    XCTAssertTrue(unanswered.takeOutput().isEmpty)

    let mac = mac()
    XCTAssertNil(try mac.receive(device().takeOutput()))
    assertFails(.rejected) { try mac.receive(Data([0, 0])) }
    XCTAssertTrue(mac.takeOutput().isEmpty)
  }

  func testAnyChangedBitInTheThreeMessagesEndsTheHandshake() throws {
    for position in 0..<99 {
      let mac = mac()
      var first = try device().takeOutput()
      first[position] ^= 1 << (position % 8)
      assertFails(position < 16 ? .unknownRegistration : .rejected, "1 通目の \(position)") {
        try mac.receive(first)
      }
      XCTAssertTrue(mac.takeOutput().isEmpty)
    }
    for position in 0..<83 {
      let (device, mac) = (try device(), mac())
      XCTAssertNil(try mac.receive(device.takeOutput()))
      var second = mac.takeOutput()
      second[position] ^= 1 << (position % 8)
      assertFails(.rejected, "2 通目の \(position)") { try device.receive(second) }
      XCTAssertTrue(device.takeOutput().isEmpty)
    }
    for position in 0..<99 {
      let (device, mac) = (try device(), mac())
      XCTAssertNil(try mac.receive(device.takeOutput()))
      var third = try XCTUnwrap(device.receive(mac.takeOutput())).takeRecords()[0]
      third[position] ^= 1 << (position % 8)
      assertFails(.rejected, "3 通目の \(position)") { try mac.receive(third) }
    }
  }

  func testAMessageOfAnotherLengthEndsTheHandshakeBeforeTheRestArrives() throws {
    for length in [0, 80, 82, 65_535] {
      let header = Data([UInt8(length >> 8), UInt8(length & 0xFF)])
      assertFails(.rejected, "\(length)") {
        try self.mac().receive(self.secret.registrationId + header)
      }
      assertFails(.rejected, "\(length)") { try self.device().receive(header) }
    }
  }

  func testAMacWithAnotherKeyCannotAnswer() throws {
    let other = P256.KeyAgreement.PrivateKey().publicKey
    assertFails(.rejected) { try self.mac().receive(self.device(to: other).takeOutput()) }

    let impostor = makeMac(
      ClaimedKey(publicKey: macKey.publicKey), expecting: .anyDevice(registering: secret))
    assertFails(.rejected) { try impostor.receive(self.device().takeOutput()) }
  }

  func testADeviceWithoutTheSecretOrItsKeyCannotFinish() throws {
    XCTAssertNotNil(try finish(knowing: secret, deviceKey))
    assertFails(.rejected, "合言葉") {
      try self.finish(knowing: RegistrationSecret(), self.deviceKey)
    }
    assertFails(.rejected, "固定の鍵") {
      try self.finish(knowing: self.secret, ClaimedKey(publicKey: self.deviceKey.publicKey))
    }
  }

  private func finish<DeviceKey: DiffieHellmanKeyAgreement>(
    knowing known: RegistrationSecret, _ deviceKey: DeviceKey
  ) throws -> SecureChannel? where DeviceKey.PublicKey == P256.KeyAgreement.PublicKey {
    let mac = mac()
    let initiator = try NoiseInitiator<NoiseP256>(
      prologue: Data("orbe-remote-1\0".utf8) + secret.registrationId,
      responderKey: macKey.publicKey, presharedKey: known.presharedKey,
      ephemeralKey: P256.KeyAgreement.PrivateKey())
    XCTAssertNil(try mac.receive(secret.registrationId + initiator.message.withLength))
    let reply = Data(mac.takeOutput().dropFirst(2))
    XCTAssertFalse(reply.isEmpty)
    let finished = try initiator.finish(reading: reply, staticKey: deviceKey)
    let channel = try mac.receive(finished.message.withLength)
    XCTAssertEqual(
      channel?.session.linkSecret, RegistrationSecret(finished.keys.additional, for: .link))
    return channel
  }

  func testAMessageOfAnotherHandshakeIsRefused() throws {
    let (device, mac) = (try device(), mac())
    let (otherDevice, otherMac) = (try self.device(), self.mac())
    XCTAssertNil(try mac.receive(device.takeOutput()))
    XCTAssertNil(try otherMac.receive(otherDevice.takeOutput()))
    let second = mac.takeOutput()
    assertFails(.rejected) { try otherDevice.receive(second) }
    let third = try XCTUnwrap(device.receive(second)).takeRecords()[0]
    assertFails(.rejected) { try otherMac.receive(third) }
  }

  func testTheHandshakeEndsTenSecondsAfterTheFirstByte() throws {
    let (device, mac) = (try device(), mac())
    XCTAssertEqual(device.deadline, clock.now + .seconds(10))
    clock.advance(3)
    XCTAssertNil(mac.deadline)
    let first = device.takeOutput()
    XCTAssertNil(try mac.receive(first.prefix(1)))
    XCTAssertEqual(mac.deadline, clock.now + .seconds(10))
    clock.advance(6.9)
    XCTAssertNil(try mac.receive(first.dropFirst()))
    let onDevice = try XCTUnwrap(device.receive(mac.takeOutput()))
    clock.advance(3.2)
    assertFails(.timedOut) { try mac.receive(onDevice.takeOutput()) }

    let late = try self.device()
    let answer = self.mac()
    XCTAssertNil(try answer.receive(late.takeOutput()))
    clock.advance(10)
    assertFails(.timedOut) { try late.receive(answer.takeOutput()) }
  }
}
