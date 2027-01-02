import CryptoKit
import Dispatch
import Foundation

public enum ExpectedPeer: Sendable {
  case anyDevice(registering: RegistrationSecret)
  case device(PeerPublicKey, linkSecret: RegistrationSecret)

  fileprivate var secret: RegistrationSecret {
    switch self {
    case .anyDevice(let secret), .device(_, let secret): secret
    }
  }

  fileprivate func includes(_ key: PeerPublicKey) -> Bool {
    switch self {
    case .anyDevice: true
    case .device(let expected, _): key == expected
    }
  }
}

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
    with peerKey: PeerPublicKey, by secret: RegistrationSecret, keys: borrowing NoiseKeys
  ) -> SecureSession {
    SecureSession(
      registrationId: secret.registrationId, peerKey: peerKey, handshakeHash: keys.handshakeHash,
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
  private let queue: DispatchQueue
  private let startedAt: ContinuousClock.Instant
  private let now: () -> ContinuousClock.Instant
  private let deviceKey: StaticKey
  private let macKey: PeerPublicKey
  private let secret: RegistrationSecret
  private var initiator: NoiseInitiator<NoiseP256>?
  private var reader = MessageReader()
  private var output: Data

  public init<Key: DiffieHellmanKeyAgreement>(
    deviceKey: Key, macKey: PeerPublicKey, secret: RegistrationSecret, queue: DispatchQueue,
    now: @escaping () -> ContinuousClock.Instant
  ) throws(SecureChannelFailure) where Key.PublicKey == P256.KeyAgreement.PublicKey {
    let registrationId = secret.registrationId
    let initiator = try NoiseInitiator<NoiseP256>(
      prologue: Handshake.prologue(registrationId), responderKey: macKey.key,
      presharedKey: secret.presharedKey, ephemeralKey: P256.KeyAgreement.PrivateKey())
    output = registrationId + initiator.message.withLength
    self.initiator = consume initiator
    self.queue = queue
    self.deviceKey = StaticKey(deviceKey)
    self.macKey = macKey
    self.secret = secret
    self.now = now
    startedAt = now()
  }

  public var deadline: ContinuousClock.Instant {
    dispatchPrecondition(condition: .onQueue(queue))
    return startedAt + Handshake.longestTime
  }

  public func takeOutput() -> Data {
    dispatchPrecondition(condition: .onQueue(queue))
    defer { output = Data() }
    return output
  }

  public func receive(_ bytes: Data) throws(SecureChannelFailure) -> SecureChannel? {
    dispatchPrecondition(condition: .onQueue(queue))
    do {
      return try read(bytes)
    } catch {
      (reader, output) = (MessageReader(), Data())
      throw error
    }
  }

  private func read(_ bytes: Data) throws(SecureChannelFailure) -> SecureChannel? {
    guard let initiator = initiator.take() else { throw .rejected }
    guard now() < startedAt + Handshake.longestTime else { throw .timedOut }
    reader.append(bytes)
    guard let second = try reader.message(of: Handshake.secondLengths) else {
      self.initiator = consume initiator
      return nil
    }
    let finished = try initiator.finish(reading: second, staticKey: deviceKey)
    return try SecureChannel(
      session: Handshake.session(with: macKey, by: secret, keys: finished.keys),
      sealer: RecordSealer(finished.keys.initiator), opener: RecordOpener(finished.keys.responder),
      unread: reader, output: finished.message.withLength, startedAt: startedAt, queue: queue,
      now: now)
  }
}

public final class MacHandshake {
  private enum Stage: ~Copyable {
    case identifying
    case identified(ExpectedPeer)
    case answered(NoiseResponder<NoiseP256>, ExpectedPeer)
  }

  private let queue: DispatchQueue
  private let now: () -> ContinuousClock.Instant
  private let macKey: StaticKey
  private let expectedPeer: (Data) -> ExpectedPeer?
  private var startedAt: ContinuousClock.Instant?
  private var identifiedBy: Data?
  private var stage: Stage? = .identifying
  private var reader = MessageReader()
  private var output = Data()

  public init<Key: DiffieHellmanKeyAgreement>(
    macKey: Key, expecting expectedPeer: @escaping (_ registrationId: Data) -> ExpectedPeer?,
    queue: DispatchQueue, now: @escaping () -> ContinuousClock.Instant
  ) where Key.PublicKey == P256.KeyAgreement.PublicKey {
    self.macKey = StaticKey(macKey)
    self.expectedPeer = expectedPeer
    self.queue = queue
    self.now = now
  }

  public var deadline: ContinuousClock.Instant? {
    dispatchPrecondition(condition: .onQueue(queue))
    return startedAt.map { $0 + Handshake.longestTime }
  }

  // どの登録への接続か。知らない登録を名乗った相手では、値が無い。
  public var registrationId: Data? {
    dispatchPrecondition(condition: .onQueue(queue))
    return identifiedBy
  }

  public func takeOutput() -> Data {
    dispatchPrecondition(condition: .onQueue(queue))
    defer { output = Data() }
    return output
  }

  public func receive(_ bytes: Data) throws(SecureChannelFailure) -> SecureChannel? {
    dispatchPrecondition(condition: .onQueue(queue))
    do {
      return try read(bytes)
    } catch {
      (reader, output) = (MessageReader(), Data())
      throw error
    }
  }

  private func read(_ bytes: Data) throws(SecureChannelFailure) -> SecureChannel? {
    guard var stage = stage.take() else { throw .rejected }
    let startedAt = self.startedAt ?? now()
    self.startedAt = startedAt
    guard now() < startedAt + Handshake.longestTime else { throw .timedOut }
    reader.append(bytes)
    while true {
      switch consume stage {
      case .identifying:
        guard let registrationId = reader.take(Handshake.registrationIdLength) else {
          self.stage = .identifying
          return nil
        }
        guard let peer = expectedPeer(registrationId), peer.secret.registrationId == registrationId
        else { throw .unknownRegistration }
        identifiedBy = registrationId
        stage = .identified(peer)
      case .identified(let peer):
        guard let first = try reader.message(of: Handshake.firstLengths) else {
          self.stage = .identified(peer)
          return nil
        }
        let responder = try NoiseResponder<NoiseP256>(
          reading: first, prologue: Handshake.prologue(peer.secret.registrationId),
          staticKey: macKey, presharedKey: peer.secret.presharedKey,
          ephemeralKey: P256.KeyAgreement.PrivateKey())
        output = responder.message.withLength
        stage = .answered(responder, peer)
      case .answered(let responder, let peer):
        guard let third = try reader.message(of: Handshake.thirdLengths) else {
          self.stage = .answered(responder, peer)
          return nil
        }
        let finished = try responder.finish(reading: third)
        let key = PeerPublicKey(finished.initiatorKey)
        guard peer.includes(key) else { throw .rejected }
        return try SecureChannel(
          session: Handshake.session(with: key, by: peer.secret, keys: finished.keys),
          sealer: RecordSealer(finished.keys.responder),
          opener: RecordOpener(finished.keys.initiator), unread: reader, output: Data(),
          startedAt: startedAt, queue: queue, now: now)
      }
    }
  }
}

extension ExpectedPeer: SecretHolding {}
extension DeviceHandshake: SecretHolding {}
extension MacHandshake: SecretHolding {}
