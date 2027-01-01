import CryptoKit
import Foundation

private enum Handshake {
  static let longestTime = Duration.seconds(10)
  static let registrationIdLength = 16
  static let firstLengths = 81...81
  static let secondLengths = 81...81
  static let thirdLengths = 97...97

  static func prologue(_ registrationId: Data) -> Data {
    Data("orbe-remote-1\0".utf8) + registrationId
  }

  static func session(
    _ registrationId: Data, with peerKey: PeerPublicKey, by secret: RegistrationSecret,
    keys: borrowing NoiseKeys
  ) -> SecureSession {
    SecureSession(
      registrationId: registrationId, peerKey: peerKey, handshakeHash: keys.handshakeHash,
      linkSecret: secret.use == .registration
        ? RegistrationSecret(keys.additional, for: .link) : nil)
  }
}

private struct StaticKey: DiffieHellmanKeyAgreement {
  let publicKey: P256.KeyAgreement.PublicKey
  private let agreement: @Sendable (P256.KeyAgreement.PublicKey) throws -> SharedSecret

  init<Key: DiffieHellmanKeyAgreement>(_ key: Key)
  where Key.PublicKey == P256.KeyAgreement.PublicKey {
    publicKey = key.publicKey
    agreement = { try key.sharedSecretFromKeyAgreement(with: $0) }
  }

  func sharedSecretFromKeyAgreement(
    with publicKeyShare: P256.KeyAgreement.PublicKey
  ) throws -> SharedSecret {
    try agreement(publicKeyShare)
  }
}

public final class DeviceHandshake {
  public let deadline: ContinuousClock.Instant
  private let startedAt: ContinuousClock.Instant
  private let now: () -> ContinuousClock.Instant
  private let deviceKey: StaticKey
  private let macKey: PeerPublicKey
  private let registrationId: Data
  private let secret: RegistrationSecret
  private var initiator: NoiseInitiator<NoiseP256>?
  private var reader = MessageReader()
  private var output: Data

  public init<Key: DiffieHellmanKeyAgreement>(
    deviceKey: Key, macKey: PeerPublicKey, secret: RegistrationSecret,
    now: @escaping () -> ContinuousClock.Instant
  ) throws(SecureChannelFailure) where Key.PublicKey == P256.KeyAgreement.PublicKey {
    registrationId = secret.registrationId
    let initiator = try NoiseInitiator<NoiseP256>(
      prologue: Handshake.prologue(registrationId), responderKey: macKey.key,
      presharedKey: secret.presharedKey, ephemeralKey: P256.KeyAgreement.PrivateKey())
    output = registrationId + initiator.message.withLength
    self.initiator = consume initiator
    self.deviceKey = StaticKey(deviceKey)
    self.macKey = macKey
    self.secret = secret
    self.now = now
    startedAt = now()
    deadline = startedAt + Handshake.longestTime
  }

  public func takeOutput() -> Data {
    defer { output = Data() }
    return output
  }

  public func receive(_ bytes: Data) throws(SecureChannelFailure) -> SecureChannel? {
    guard let initiator = initiator.take() else { throw .rejected }
    guard now() < deadline else { throw .timedOut }
    reader.append(bytes)
    guard let second = try reader.message(of: Handshake.secondLengths) else {
      self.initiator = consume initiator
      return nil
    }
    let finished = try initiator.finish(reading: second, staticKey: deviceKey)
    return try SecureChannel(
      session: Handshake.session(
        registrationId, with: macKey, by: secret, keys: finished.keys),
      sealer: RecordSealer(finished.keys.initiator), opener: RecordOpener(finished.keys.responder),
      unread: reader, output: finished.message.withLength, startedAt: startedAt, now: now)
  }
}

public final class MacHandshake {
  private enum Stage: ~Copyable {
    case identifying
    case identified(Data, RegistrationSecret)
    case answered(NoiseResponder<NoiseP256>, Data, RegistrationSecret)
  }

  private let now: () -> ContinuousClock.Instant
  private let macKey: StaticKey
  private let secretForRegistration: (Data) -> RegistrationSecret?
  private var startedAt: ContinuousClock.Instant?
  private var stage: Stage? = .identifying
  private var reader = MessageReader()
  private var output = Data()

  public init<Key: DiffieHellmanKeyAgreement>(
    macKey: Key, secretForRegistration: @escaping (Data) -> RegistrationSecret?,
    now: @escaping () -> ContinuousClock.Instant
  ) where Key.PublicKey == P256.KeyAgreement.PublicKey {
    self.macKey = StaticKey(macKey)
    self.secretForRegistration = secretForRegistration
    self.now = now
  }

  public var deadline: ContinuousClock.Instant? { startedAt.map { $0 + Handshake.longestTime } }

  public func takeOutput() -> Data {
    defer { output = Data() }
    return output
  }

  public func receive(_ bytes: Data) throws(SecureChannelFailure) -> SecureChannel? {
    let startedAt = self.startedAt ?? now()
    self.startedAt = startedAt
    guard now() < startedAt + Handshake.longestTime else { throw .timedOut }
    reader.append(bytes)
    while true {
      switch stage.take() {
      case .identifying?:
        guard let registrationId = reader.take(Handshake.registrationIdLength) else {
          stage = .identifying
          return nil
        }
        guard let secret = secretForRegistration(registrationId) else {
          throw .unknownRegistration
        }
        stage = .identified(registrationId, secret)
      case .identified(let registrationId, let secret)?:
        guard let first = try reader.message(of: Handshake.firstLengths) else {
          stage = .identified(registrationId, secret)
          return nil
        }
        let responder = try NoiseResponder<NoiseP256>(
          reading: first, prologue: Handshake.prologue(registrationId), staticKey: macKey,
          presharedKey: secret.presharedKey, ephemeralKey: P256.KeyAgreement.PrivateKey())
        output = responder.message.withLength
        stage = .answered(responder, registrationId, secret)
      case .answered(let responder, let registrationId, let secret)?:
        guard let third = try reader.message(of: Handshake.thirdLengths) else {
          stage = .answered(responder, registrationId, secret)
          return nil
        }
        let finished = try responder.finish(reading: third)
        return try SecureChannel(
          session: Handshake.session(
            registrationId, with: PeerPublicKey(finished.initiatorKey), by: secret,
            keys: finished.keys),
          sealer: RecordSealer(finished.keys.responder),
          opener: RecordOpener(finished.keys.initiator), unread: reader, output: Data(),
          startedAt: startedAt, now: now)
      case nil: throw .rejected
      }
    }
  }
}

extension DeviceHandshake: SecretHolding {}
extension MacHandshake: SecretHolding {}
