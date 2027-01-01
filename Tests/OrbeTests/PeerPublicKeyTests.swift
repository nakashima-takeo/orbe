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

private enum CountedP256: NoiseCurve {
  typealias PrivateKey = CountedKey

  static let name = NoiseP256.name
  static let publicKeyLength = NoiseP256.publicKeyLength

  static func bytes(of key: P256.KeyAgreement.PublicKey) -> Data { NoiseP256.bytes(of: key) }

  static func publicKey(from bytes: Data) -> P256.KeyAgreement.PublicKey? {
    NoiseP256.publicKey(from: bytes)
  }
}

final class PeerPublicKeyTests: OrbeTestCase {
  private let presharedKey = SymmetricKey(size: .bits256)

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

  func testAnInvalidPointEndsTheHandshakeBeforeAnyCalculationWithIt() throws {
    let refused = try vectors().refused.filter { $0.key.count == 65 }
    XCTAssertEqual(refused.count, 42)
    for (name, key) in refused {
      let macKey = CountedKey()
      let (macEphemeral, deviceEphemeral) = (CountedKey(), CountedKey())
      assertFails(.rejected, "E_D \(name)") {
        try self.respond(to: key + Data(count: 16), macKey, macEphemeral).message
      }
      XCTAssertEqual(macKey.useCount + macEphemeral.useCount, 0, "E_D \(name)")

      let deviceKey = CountedKey()
      assertFails(.rejected, "E_M \(name)") {
        try self.initiate(to: macKey, deviceEphemeral)
          .finish(reading: key + Data(count: 16), staticKey: deviceKey).message
      }
      XCTAssertEqual(deviceKey.useCount, 0, "E_M \(name)")
      XCTAssertEqual(deviceEphemeral.useCount, 1, "E_M \(name)")

      let ephemeralKey = CountedKey()
      assertFails(.rejected, "S_D \(name)") {
        try self.introduce(key, agreeingWith: CountedKey(), to: ephemeralKey)
      }
      XCTAssertEqual(ephemeralKey.useCount, 1, "S_D \(name)")
    }
    let (deviceKey, ephemeralKey) = (CountedKey(), CountedKey())
    let introduced = try introduce(
      deviceKey.publicKey.x963Representation, agreeingWith: deviceKey, to: ephemeralKey)
    XCTAssertEqual(introduced, PeerPublicKey(deviceKey.publicKey))
    XCTAssertEqual(ephemeralKey.useCount, 2)
  }

  private func initiate(
    to macKey: CountedKey, _ ephemeralKey: CountedKey
  ) throws -> NoiseInitiator<CountedP256> {
    try NoiseInitiator(
      prologue: Data(), responderKey: macKey.publicKey, presharedKey: presharedKey,
      ephemeralKey: ephemeralKey)
  }

  private func respond(
    to first: Data, _ macKey: CountedKey, _ ephemeralKey: CountedKey
  ) throws -> NoiseResponder<CountedP256> {
    try NoiseResponder(
      reading: first, prologue: Data(), staticKey: macKey, presharedKey: presharedKey,
      ephemeralKey: ephemeralKey)
  }

  private func introduce(
    _ staticKey: Data, agreeingWith deviceKey: CountedKey, to macEphemeralKey: CountedKey
  ) throws -> PeerPublicKey {
    let (macKey, ephemeralKey) = (CountedKey(), P256.KeyAgreement.PrivateKey())
    let ephemeral = ephemeralKey.publicKey.x963Representation
    var state = NoiseSymmetricState(
      protocolName: "Noise_XKpsk3_P256_AESGCM_SHA256", prologue: Data())
    state.mixHash(macKey.publicKey.x963Representation)
    state.mixHash(ephemeral)
    state.mixKey(ephemeral)
    state.mixKey(try ephemeralKey.sharedSecretFromKeyAgreement(with: macKey.publicKey))
    let first = ephemeral + (try state.encryptAndHash(Data()))
    let mac = try respond(to: first, macKey, macEphemeralKey)

    let reply = mac.message
    let macEphemeral = try P256.KeyAgreement.PublicKey(x963Representation: reply.prefix(65))
    state.mixHash(reply.prefix(65))
    state.mixKey(reply.prefix(65))
    state.mixKey(try ephemeralKey.sharedSecretFromKeyAgreement(with: macEphemeral))
    _ = try state.decryptAndHash(reply.dropFirst(65))

    let sealedKey = try state.encryptAndHash(staticKey)
    state.mixKey(try deviceKey.sharedSecretFromKeyAgreement(with: macEphemeral))
    state.mixKeyAndHash(presharedKey)
    let last = sealedKey + (try state.encryptAndHash(Data()))
    return PeerPublicKey(try mac.finish(reading: last).initiatorKey)
  }
}
