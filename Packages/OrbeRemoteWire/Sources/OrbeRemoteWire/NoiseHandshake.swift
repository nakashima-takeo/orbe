import CryptoKit
import Foundation

protocol NoiseCurve {
  associatedtype PrivateKey: DiffieHellmanKeyAgreement
  typealias PublicKey = PrivateKey.PublicKey

  static var name: String { get }
  static var publicKeyLength: Int { get }
  static func bytes(of key: PublicKey) -> Data
  static func publicKey(from bytes: Data) -> PublicKey?
}

extension NoiseCurve {
  fileprivate static func initialState(
    prologue: Data, responderKey: PublicKey
  ) -> NoiseSymmetricState {
    var state = NoiseSymmetricState(
      protocolName: "Noise_XKpsk3_\(name)_AESGCM_SHA256", prologue: prologue)
    state.mixHash(bytes(of: responderKey))
    return state
  }

  fileprivate static func receivedKey(
    _ bytes: Data
  ) throws(SecureChannelFailure) -> PublicKey {
    guard let key = publicKey(from: bytes) else { throw .rejected }
    return key
  }
}

enum NoiseP256: NoiseCurve {
  typealias PrivateKey = P256.KeyAgreement.PrivateKey

  static let name = "P256"
  static let publicKeyLength = 65

  static func bytes(of key: P256.KeyAgreement.PublicKey) -> Data { key.x963Representation }

  static func publicKey(from bytes: Data) -> P256.KeyAgreement.PublicKey? {
    PeerPublicKey(x963Representation: bytes)?.key
  }
}

extension DiffieHellmanKeyAgreement {
  fileprivate func agree(with key: PublicKey) throws(SecureChannelFailure) -> SharedSecret {
    do { return try sharedSecretFromKeyAgreement(with: key) } catch { throw .ownKeyUnusable }
  }
}

struct NoiseInitiator<Curve: NoiseCurve>: ~Copyable {
  struct Finished: ~Copyable {
    let message: Data
    var keys: NoiseKeys
  }

  let message: Data
  private var state: NoiseSymmetricState
  private let ephemeralKey: Curve.PrivateKey
  private let presharedKey: SymmetricKey

  init(
    prologue: Data, responderKey: Curve.PublicKey, presharedKey: SymmetricKey,
    ephemeralKey: Curve.PrivateKey, payload: Data = Data()
  ) throws(SecureChannelFailure) {
    let ephemeral = Curve.bytes(of: ephemeralKey.publicKey)
    var state = Curve.initialState(prologue: prologue, responderKey: responderKey)
    state.mixHash(ephemeral)
    state.mixKey(ephemeral)
    state.mixKey(try ephemeralKey.agree(with: responderKey))
    message = ephemeral + (try state.encryptAndHash(payload))
    self.state = state
    self.ephemeralKey = ephemeralKey
    self.presharedKey = presharedKey
  }

  consuming func finish<StaticKey: DiffieHellmanKeyAgreement>(
    reading reply: Data, staticKey: StaticKey, payload: Data = Data()
  ) throws(SecureChannelFailure) -> Finished where StaticKey.PublicKey == Curve.PublicKey {
    let ephemeral = reply.prefix(Curve.publicKeyLength)
    let responderEphemeral = try Curve.receivedKey(ephemeral)
    state.mixHash(ephemeral)
    state.mixKey(ephemeral)
    state.mixKey(try ephemeralKey.agree(with: responderEphemeral))
    _ = try state.decryptAndHash(reply.dropFirst(Curve.publicKeyLength))

    let sealedKey = try state.encryptAndHash(Curve.bytes(of: staticKey.publicKey))
    state.mixKey(try staticKey.agree(with: responderEphemeral))
    state.mixKeyAndHash(presharedKey)
    let message = sealedKey + (try state.encryptAndHash(payload))
    return Finished(message: message, keys: state.split())
  }
}

struct NoiseResponder<Curve: NoiseCurve>: ~Copyable {
  struct Finished: ~Copyable {
    let initiatorKey: Curve.PublicKey
    var keys: NoiseKeys
  }

  let message: Data
  private var state: NoiseSymmetricState
  private let ephemeralKey: Curve.PrivateKey
  private let presharedKey: SymmetricKey

  init<StaticKey: DiffieHellmanKeyAgreement>(
    reading first: Data, prologue: Data, staticKey: StaticKey, presharedKey: SymmetricKey,
    ephemeralKey: Curve.PrivateKey, payload: Data = Data()
  ) throws(SecureChannelFailure) where StaticKey.PublicKey == Curve.PublicKey {
    var state = Curve.initialState(prologue: prologue, responderKey: staticKey.publicKey)
    let received = first.prefix(Curve.publicKeyLength)
    let initiatorEphemeral = try Curve.receivedKey(received)
    state.mixHash(received)
    state.mixKey(received)
    state.mixKey(try staticKey.agree(with: initiatorEphemeral))
    _ = try state.decryptAndHash(first.dropFirst(Curve.publicKeyLength))

    let ephemeral = Curve.bytes(of: ephemeralKey.publicKey)
    state.mixHash(ephemeral)
    state.mixKey(ephemeral)
    state.mixKey(try ephemeralKey.agree(with: initiatorEphemeral))
    message = ephemeral + (try state.encryptAndHash(payload))
    self.state = state
    self.ephemeralKey = ephemeralKey
    self.presharedKey = presharedKey
  }

  consuming func finish(reading last: Data) throws(SecureChannelFailure) -> Finished {
    let sealedKeyLength = Curve.publicKeyLength + NoiseCipherState.tagLength
    let initiatorKey = try Curve.receivedKey(
      try state.decryptAndHash(last.prefix(sealedKeyLength)))
    state.mixKey(try ephemeralKey.agree(with: initiatorKey))
    state.mixKeyAndHash(presharedKey)
    _ = try state.decryptAndHash(last.dropFirst(sealedKeyLength))
    return Finished(initiatorKey: initiatorKey, keys: state.split())
  }
}
