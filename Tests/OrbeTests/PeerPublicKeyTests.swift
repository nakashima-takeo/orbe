import CryptoKit
import XCTest

@testable import OrbeRemoteWire

private struct PublicKeyVectors: Decodable {
  struct Valid: Decodable {
    let id: Int
    let publicKey: Hex
    let privateKey: Hex
    let sharedSecret: Hex
  }

  struct Invalid: Decodable {
    let id: Int
    let publicKey: Hex
  }

  struct Other: Decodable {
    let kind: String
    let publicKey: Hex
  }

  let valid: [Valid]
  let invalid: [Invalid]
  let others: [Other]

  var refused: [(name: String, key: Data)] {
    invalid.map { ("\($0.id)", $0.publicKey.data) } + others.map { ($0.kind, $0.publicKey.data) }
  }
}

private final class CountedKey: DiffieHellmanKeyAgreement, @unchecked Sendable {
  private let key = P256.KeyAgreement.PrivateKey()
  private(set) var useCount = 0

  var publicKey: P256.KeyAgreement.PublicKey { key.publicKey }

  func sharedSecretFromKeyAgreement(
    with publicKeyShare: P256.KeyAgreement.PublicKey
  ) throws -> SharedSecret {
    useCount += 1
    return try key.sharedSecretFromKeyAgreement(with: publicKeyShare)
  }
}

final class PeerPublicKeyTests: OrbeTestCase {
  private let secret = RegistrationSecret()
  private let clock = ChannelClock()

  private func vectors() throws -> PublicKeyVectors {
    let vectors: PublicKeyVectors = try TestVectors.load("p256-public-keys.json")
    XCTAssertEqual(vectors.valid.count, 330)
    XCTAssertEqual(vectors.invalid.count, 24)
    return vectors
  }

  func testEveryPublishedValidPointIsAcceptedAndAgreesOnTheSameSecret() throws {
    for vector in try vectors().valid {
      let name = "\(vector.id)"
      let received = try XCTUnwrap(
        PeerPublicKey(x963Representation: vector.publicKey.data), name)
      XCTAssertEqual(received.x963Representation, vector.publicKey.data, name)
      XCTAssertEqual(
        PeerPublicKey(compressedRepresentation: received.compressedRepresentation), received, name)
      let secret = try P256.KeyAgreement.PrivateKey(rawRepresentation: vector.privateKey.data)
        .sharedSecretFromKeyAgreement(with: received.key)
      XCTAssertEqual(secret.withUnsafeBytes { Data($0) }, vector.sharedSecret.data, name)
    }
  }

  func testAnInvalidPointIsNeverRead() throws {
    for (name, key) in try vectors().refused {
      XCTAssertNil(PeerPublicKey(x963Representation: key), name)
      XCTAssertNil(PeerPublicKey(compressedRepresentation: key), name)
    }
  }

  func testAnInvalidPointEndsTheHandshakeBeforeAnyCalculationWithAStaticKey() throws {
    let refused = try vectors().refused.filter { $0.key.count == 65 }
    XCTAssertEqual(refused.count, 42)
    for (name, key) in refused {
      let macKey = CountedKey()
      let first = handshake(macKey)
      assertFails(.rejected, name) {
        try first.receive(self.secret.registrationId + (key + Data(count: 16)).withLength)
      }

      let deviceKey = CountedKey()
      let device = try DeviceHandshake(
        deviceKey: deviceKey, macKey: PeerPublicKey(macKey.publicKey), secret: secret,
        now: { self.clock.now })
      assertFails(.rejected, name) { try device.receive((key + Data(count: 16)).withLength) }
      XCTAssertEqual(macKey.useCount + deviceKey.useCount, 0, name)

      assertFails(.rejected, name) { try self.introduce(key, to: macKey) }
    }
    let deviceKey = P256.KeyAgreement.PrivateKey()
    let channel = try introduce(
      deviceKey.publicKey.x963Representation, to: CountedKey(), agreeingWith: deviceKey)
    XCTAssertEqual(channel?.session.peerKey, PeerPublicKey(deviceKey.publicKey))
  }

  private func handshake(_ macKey: CountedKey) -> MacHandshake {
    MacHandshake(
      macKey: macKey, secretForRegistration: { _ in self.secret }, now: { self.clock.now })
  }

  private func introduce(
    _ staticKey: Data, to macKey: CountedKey,
    agreeingWith deviceKey: P256.KeyAgreement.PrivateKey = P256.KeyAgreement.PrivateKey()
  ) throws -> SecureChannel? {
    let mac = handshake(macKey)
    let ephemeralKey = P256.KeyAgreement.PrivateKey()
    let ephemeral = ephemeralKey.publicKey.x963Representation
    var state = NoiseSymmetricState(
      protocolName: "Noise_XKpsk3_P256_AESGCM_SHA256",
      prologue: Data("orbe-remote-1\0".utf8) + secret.registrationId)
    state.mixHash(macKey.publicKey.x963Representation)
    state.mixHash(ephemeral)
    state.mixKey(ephemeral)
    state.mixKey(try ephemeralKey.sharedSecretFromKeyAgreement(with: macKey.publicKey))
    let first = ephemeral + (try state.encryptAndHash(Data()))
    _ = try mac.receive(secret.registrationId + first.withLength)

    let reply = Data(mac.takeOutput().dropFirst(2))
    let macEphemeral = try P256.KeyAgreement.PublicKey(x963Representation: reply.prefix(65))
    state.mixHash(reply.prefix(65))
    state.mixKey(reply.prefix(65))
    state.mixKey(try ephemeralKey.sharedSecretFromKeyAgreement(with: macEphemeral))
    _ = try state.decryptAndHash(reply.dropFirst(65))

    let sealedKey = try state.encryptAndHash(staticKey)
    state.mixKey(try deviceKey.sharedSecretFromKeyAgreement(with: macEphemeral))
    state.mixKeyAndHash(secret.presharedKey)
    let last = sealedKey + (try state.encryptAndHash(Data()))
    return try mac.receive(last.withLength)
  }
}
