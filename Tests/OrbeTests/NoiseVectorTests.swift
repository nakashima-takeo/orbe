import CryptoKit
import XCTest

@testable import OrbeRemoteWire

private enum Curve25519Vectors: NoiseCurve {
  typealias PrivateKey = Curve25519.KeyAgreement.PrivateKey

  static let name = "25519"
  static let publicKeyLength = 32

  static func bytes(of key: PublicKey) -> Data { key.rawRepresentation }
  static func publicKey(from bytes: Data) -> PublicKey? { try? PublicKey(rawRepresentation: bytes) }
  static func key(_ bytes: Hex) throws -> PrivateKey {
    try PrivateKey(rawRepresentation: bytes.data)
  }
}

private struct NoiseVectors: Decodable {
  struct Message: Decodable {
    let payload: Hex
    let ciphertext: Hex
  }

  struct Vector: Decodable {
    let source: String
    let `protocol`: String
    let prologue: Hex
    let presharedKey: Hex?
    let initiatorStatic: Hex
    let initiatorEphemeral: Hex
    let responderStatic: Hex
    let responderEphemeral: Hex
    let handshakeHash: Hex?
    let messages: [Message]
  }

  let vectors: [Vector]
}

private struct ConnectionVector: Decodable {
  let macKey: Hex
  let deviceKey: Hex
  let macEphemeral: Hex
  let deviceEphemeral: Hex
  let registrationId: Hex
  let presharedKey: Hex
  let messages: [Hex]
  let handshakeHash: Hex
  let linkSecret: Hex
  let content: Hex
  let deviceRecords: [Hex]
  let macRecords: [Hex]
}

final class NoiseVectorTests: OrbeTestCase {
  private typealias Curve = Curve25519Vectors

  private func vectors(_ name: String) throws -> [NoiseVectors.Vector] {
    let file: NoiseVectors = try TestVectors.load("noise-25519-vectors.json")
    return file.vectors.filter { $0.protocol == name }
  }

  func testTheHandshakeMatchesThePublishedVector() throws {
    let found = try vectors("Noise_XKpsk3_25519_AESGCM_SHA256")
    XCTAssertEqual(found.count, 1)
    for vector in found {
      let presharedKey = SymmetricKey(data: try XCTUnwrap(vector.presharedKey).data)
      let responderStatic = try Curve.key(vector.responderStatic)
      let messages = vector.messages
      let initiator = try NoiseInitiator<Curve>(
        prologue: vector.prologue.data, responderKey: responderStatic.publicKey,
        presharedKey: presharedKey, ephemeralKey: try Curve.key(vector.initiatorEphemeral),
        payload: messages[0].payload.data)
      XCTAssertEqual(initiator.message, messages[0].ciphertext.data)
      let responder = try NoiseResponder<Curve>(
        reading: initiator.message, prologue: vector.prologue.data, staticKey: responderStatic,
        presharedKey: presharedKey, ephemeralKey: try Curve.key(vector.responderEphemeral),
        payload: messages[1].payload.data)
      XCTAssertEqual(responder.message, messages[1].ciphertext.data)
      let initiatorStatic = try Curve.key(vector.initiatorStatic)
      var sent = try initiator.finish(
        reading: messages[1].ciphertext.data, staticKey: initiatorStatic,
        payload: messages[2].payload.data)
      XCTAssertEqual(sent.message, messages[2].ciphertext.data)
      var received = try responder.finish(reading: messages[2].ciphertext.data)
      XCTAssertEqual(
        received.initiatorKey.rawRepresentation, initiatorStatic.publicKey.rawRepresentation)
      try assertTransport(of: vector, initiator: &sent.keys, responder: &received.keys)
    }
  }

  func testTheSymmetricStateMatchesThePublishedVectorsWithoutAPresharedKey() throws {
    let found = try vectors("Noise_XK_25519_AESGCM_SHA256")
    XCTAssertEqual(found.count, 2)
    for vector in found {
      var initiator = NoiseSymmetricState(
        protocolName: vector.protocol, prologue: vector.prologue.data)
      var responder = NoiseSymmetricState(
        protocolName: vector.protocol, prologue: vector.prologue.data)
      let initiatorStatic = try Curve.key(vector.initiatorStatic)
      let initiatorEphemeral = try Curve.key(vector.initiatorEphemeral)
      let responderStatic = try Curve.key(vector.responderStatic)
      let responderEphemeral = try Curve.key(vector.responderEphemeral)
      initiator.mixHash(responderStatic.publicKey.rawRepresentation)
      responder.mixHash(responderStatic.publicKey.rawRepresentation)

      try exchange(
        vector.messages[0], from: &initiator, to: &responder, ephemeral: initiatorEphemeral,
        peer: responderStatic)
      try exchange(
        vector.messages[1], from: &responder, to: &initiator, ephemeral: responderEphemeral,
        peer: initiatorEphemeral)

      let sealedKey = try initiator.encryptAndHash(initiatorStatic.publicKey.rawRepresentation)
      XCTAssertEqual(
        try responder.decryptAndHash(sealedKey), initiatorStatic.publicKey.rawRepresentation)
      initiator.mixKey(
        try initiatorStatic.sharedSecretFromKeyAgreement(with: responderEphemeral.publicKey))
      responder.mixKey(
        try responderEphemeral.sharedSecretFromKeyAgreement(with: initiatorStatic.publicKey))
      let last = vector.messages[2]
      let sealedPayload = try initiator.encryptAndHash(last.payload.data)
      XCTAssertEqual(sealedKey + sealedPayload, last.ciphertext.data, vector.source)
      XCTAssertEqual(try responder.decryptAndHash(sealedPayload), last.payload.data)
      var sending = initiator.split()
      var receiving = responder.split()
      try assertTransport(of: vector, initiator: &sending, responder: &receiving)
    }
  }

  private func exchange(
    _ message: NoiseVectors.Message, from sender: inout NoiseSymmetricState,
    to receiver: inout NoiseSymmetricState, ephemeral: Curve.PrivateKey, peer: Curve.PrivateKey
  ) throws {
    let key = ephemeral.publicKey.rawRepresentation
    sender.mixHash(key)
    sender.mixKey(try ephemeral.sharedSecretFromKeyAgreement(with: peer.publicKey))
    let sealed = try sender.encryptAndHash(message.payload.data)
    XCTAssertEqual(key + sealed, message.ciphertext.data)
    receiver.mixHash(key)
    receiver.mixKey(try peer.sharedSecretFromKeyAgreement(with: ephemeral.publicKey))
    XCTAssertEqual(try receiver.decryptAndHash(sealed), message.payload.data)
  }

  private func assertTransport(
    of vector: NoiseVectors.Vector, initiator: inout NoiseKeys, responder: inout NoiseKeys
  ) throws {
    XCTAssertEqual(initiator.handshakeHash, responder.handshakeHash, vector.source)
    if let hash = vector.handshakeHash { XCTAssertEqual(initiator.handshakeHash, hash.data) }
    for (index, message) in vector.messages.enumerated().dropFirst(3) {
      let (payload, ciphertext) = (message.payload.data, message.ciphertext.data)
      if index.isMultiple(of: 2) {
        XCTAssertEqual(try initiator.initiator.encrypt(payload, authenticating: Data()), ciphertext)
        XCTAssertEqual(try responder.initiator.decrypt(ciphertext, authenticating: Data()), payload)
      } else {
        XCTAssertEqual(try responder.responder.encrypt(payload, authenticating: Data()), ciphertext)
        XCTAssertEqual(try initiator.responder.decrypt(ciphertext, authenticating: Data()), payload)
      }
    }
  }

  func testTheP256ConnectionMatchesASeparateImplementation() throws {
    let vector: ConnectionVector = try TestVectors.load("secure-connection-vector.json")
    let key = { (bytes: Hex) in try P256.KeyAgreement.PrivateKey(rawRepresentation: bytes.data) }
    let prologue = Data("orbe-remote-1\0".utf8) + vector.registrationId.data
    let presharedKey = SymmetricKey(data: vector.presharedKey.data)
    let macKey = try key(vector.macKey)
    let initiator = try NoiseInitiator<NoiseP256>(
      prologue: prologue, responderKey: macKey.publicKey, presharedKey: presharedKey,
      ephemeralKey: try key(vector.deviceEphemeral))
    XCTAssertEqual(initiator.message, vector.messages[0].data)
    let responder = try NoiseResponder<NoiseP256>(
      reading: initiator.message, prologue: prologue, staticKey: macKey,
      presharedKey: presharedKey, ephemeralKey: try key(vector.macEphemeral))
    XCTAssertEqual(responder.message, vector.messages[1].data)
    var sent = try initiator.finish(
      reading: responder.message, staticKey: try key(vector.deviceKey))
    XCTAssertEqual(sent.message, vector.messages[2].data)
    var received = try responder.finish(reading: sent.message)
    for (hash, linkSecret) in [
      (sent.keys.handshakeHash, sent.keys.additional),
      (received.keys.handshakeHash, received.keys.additional),
    ] {
      XCTAssertEqual(hash, vector.handshakeHash.data)
      XCTAssertEqual(linkSecret, SymmetricKey(data: vector.linkSecret.data))
    }
    let records = [Data([0]) + vector.content.data, Data([1])]
    for (index, record) in records.enumerated() {
      XCTAssertEqual(
        try sent.keys.initiator.encrypt(record, authenticating: Data()),
        vector.deviceRecords[index].data)
      XCTAssertEqual(
        try received.keys.responder.encrypt(record, authenticating: Data()),
        vector.macRecords[index].data)
    }
  }
}
