import CryptoKit
import XCTest

@testable import OrbeRemoteClient
@testable import OrbeRemoteWire

private struct SecretVector: Decodable {
  struct Code: Decodable {
    let deviceNonce: Hex
    let digits: String
  }

  let secret: Hex
  let registrationId: Hex
  let presharedKey: Hex
  let relay: URL
  let relayToken: Hex
  let handshakeHash: Hex
  let macNonce: Hex
  let codes: [Code]
}

final class RegistrationSecretTests: OrbeTestCase {
  private func vector() throws -> SecretVector {
    try TestVectors.load("secure-connection-vector.json")
  }

  func testTheValuesMatchASeparateImplementationForBothUses() throws {
    let vector = try vector()
    for use in [RegistrationSecret.Use.registration, .link] {
      let secret = try XCTUnwrap(RegistrationSecret(vector.secret.data, for: use))
      XCTAssertEqual(secret.bytes, vector.secret.data)
      XCTAssertEqual(secret.registrationId, vector.registrationId.data)
      XCTAssertEqual(secret.presharedKey, SymmetricKey(data: vector.presharedKey.data))
      XCTAssertEqual(secret.relayToken(for: vector.relay), vector.relayToken.data)
      let text = vector.relay.absoluteString
      for other in [text + "/", text.replacing("example", with: "Example")] {
        let url = try XCTUnwrap(URL(string: other))
        XCTAssertNotEqual(secret.relayToken(for: url), vector.relayToken.data, other)
      }
    }
  }

  func testASecretIsExactly32BytesAndNewEachTime() {
    XCTAssertNil(RegistrationSecret(Data(count: 31), for: .link))
    XCTAssertNil(RegistrationSecret(Data(count: 33), for: .registration))
    XCTAssertNotEqual(RegistrationSecret(), RegistrationSecret())
  }

  func testTheConfirmationCodeMatchesASeparateImplementation() throws {
    let vector = try vector()
    XCTAssertTrue(vector.codes.contains { $0.digits.hasPrefix("0") })
    for code in vector.codes {
      XCTAssertEqual(
        ConfirmationCode(
          handshakeHash: vector.handshakeHash.data, deviceNonce: code.deviceNonce.data,
          macNonce: vector.macNonce.data)?.digits, code.digits)
    }
  }

  func testTheConfirmationCodeNeedsThreeValuesOf32Bytes() {
    let full = Data(count: 32)
    XCTAssertNotNil(ConfirmationCode(handshakeHash: full, deviceNonce: full, macNonce: full))
    for wrong in [Data(count: 31), Data(count: 33)] {
      XCTAssertNil(ConfirmationCode(handshakeHash: wrong, deviceNonce: full, macNonce: full))
      XCTAssertNil(ConfirmationCode(handshakeHash: full, deviceNonce: wrong, macNonce: full))
      XCTAssertNil(ConfirmationCode(handshakeHash: full, deviceNonce: full, macNonce: wrong))
    }
  }

  func testTheCodeAppearsOnBothSidesOnlyInTheAgreedOrder() throws {
    let pair = try SecurePair()
    let device = try XCTUnwrap(DeviceConfirmation(pair.device.session))
    XCTAssertNotEqual(DeviceConfirmation(pair.device.session)?.commit, device.commit)
    for length in [31, 33] {
      XCTAssertNil(MacConfirmation(pair.mac.session, commit: Data(count: length)))
      XCTAssertNil(device.reveal(after: Data(count: length)) { XCTFail("数えない") })
    }
    let mac = try XCTUnwrap(MacConfirmation(pair.mac.session, commit: device.commit))
    XCTAssertNotEqual(MacConfirmation(pair.mac.session, commit: device.commit)?.nonce, mac.nonce)
    XCTAssertThrowsError(
      try device.reveal(after: mac.nonce) { throw CocoaError(.fileWriteNoPermission) },
      "回数を保存できなければ明かさない")

    var count = 0
    let revealed = try XCTUnwrap(device.reveal(after: mac.nonce) { count += 1 })
    XCTAssertEqual(count, 1)
    XCTAssertEqual(device.commit, Data(SHA256.hash(data: revealed.nonce)))
    XCTAssertEqual(mac.code(revealing: revealed.nonce), revealed.code)
    for wrong in [Data(count: 32), revealed.nonce.dropLast(), revealed.nonce + [0]] {
      XCTAssertNil(mac.code(revealing: wrong))
    }
  }

  func testAConnectionWithALinkSecretHasNoCode() throws {
    let linkSecret = try XCTUnwrap(SecurePair().device.session.linkSecret)
    let session = try SecurePair(secret: linkSecret).device.session
    XCTAssertNil(DeviceConfirmation(session))
    XCTAssertNil(MacConfirmation(session, commit: Data(count: 32)))
  }

  func testTheTextOfATypeHoldingASecretIsTheSameForEverySecret() throws {
    let texts = try (0..<2).map { index in
      let secret = RegistrationSecret()
      let pair = try SecurePair(secret: secret)
      try pair.device.send(Data("content \(index)".utf8))
      let handshake = try DeviceHandshake(
        deviceKey: P256.KeyAgreement.PrivateKey(),
        macKey: PeerPublicKey(P256.KeyAgreement.PrivateKey().publicKey), secret: secret,
        queue: .main, now: { .now })
      let peer = ExpectedPeer.anyDevice(registering: secret)
      let mac = MacHandshake(
        macKey: P256.KeyAgreement.PrivateKey(), expecting: { _ in peer }, queue: .main,
        now: { .now })
      let device = try XCTUnwrap(DeviceConfirmation(pair.device.session))
      let confirmation = try XCTUnwrap(
        MacConfirmation(pair.mac.session, commit: device.commit))
      let revealed = try XCTUnwrap(device.reveal(after: confirmation.nonce) {})
      pair.mac.append(pair.device.takeOutput())
      let content = try XCTUnwrap(pair.mac.next())
      let relay = try XCTUnwrap(URL(string: "https://relay-\(index).example.com"))
      let role = RelaySocket.Role.mac(token: .remoteNonce(), allowing: [secret])
      let values: [Any] = [
        secret, pair.device, pair.device.session, content, handshake, mac, peer,
        pair.device.session.linkSecret as Any, device, confirmation, revealed.code,
        RevealCount(registrationId: secret.registrationId), RemoteEndpoint.relay(relay), role,
        RelaySocket.Role.device(secret), RelaySocket(to: relay, as: role, queue: .main),
      ]
      return values.map(Self.text)
    }
    XCTAssertEqual(texts[0], texts[1])
  }

  private static func text(of value: Any) -> String {
    var dumped = ""
    Swift.dump(value, to: &dumped)
    return "\(value) \(String(reflecting: value)) \(dumped)"
  }
}
