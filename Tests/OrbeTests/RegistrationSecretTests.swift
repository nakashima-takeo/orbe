import CryptoKit
import XCTest

@testable import OrbeRemoteWire

private struct SecretVector: Decodable {
  struct Code: Decodable {
    let deviceNonce: Hex
    let digits: String
  }

  let secret: Hex
  let registrationId: Hex
  let presharedKey: Hex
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
      XCTAssertEqual(secret.relayToken, vector.relayToken.data)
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

  func testTheTextOfATypeHoldingASecretIsTheSameForEverySecret() throws {
    let texts = try (0..<2).map { index in
      let secret = RegistrationSecret()
      let pair = try SecurePair(secret: secret)
      try pair.device.send(Data("content \(index)".utf8))
      let handshake = try DeviceHandshake(
        deviceKey: P256.KeyAgreement.PrivateKey(),
        macKey: PeerPublicKey(P256.KeyAgreement.PrivateKey().publicKey), secret: secret,
        now: { .now })
      let mac = MacHandshake(
        macKey: P256.KeyAgreement.PrivateKey(), secretForRegistration: { _ in secret },
        now: { .now })
      return [secret, pair.device, handshake, mac, pair.device.session.linkSecret as Any]
        .map(Self.text)
    }
    XCTAssertEqual(texts[0], texts[1])
  }

  private static func text(of value: Any) -> String {
    var dumped = ""
    Swift.dump(value, to: &dumped)
    return "\(value) \(String(reflecting: value)) \(dumped)"
  }
}
