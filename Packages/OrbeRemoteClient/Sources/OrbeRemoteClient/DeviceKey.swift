import CryptoKit
import Foundation
import OrbeRemoteWire

public struct DeviceKey: Sendable {
  typealias Now = () -> ContinuousClock.Instant

  private let begin:
    @Sendable (PeerPublicKey, RegistrationSecret, DispatchQueue, @escaping Now)
      throws(SecureChannelFailure) -> DeviceHandshake

  public init<Key: DiffieHellmanKeyAgreement & Sendable>(_ key: Key)
  where Key.PublicKey == P256.KeyAgreement.PublicKey {
    begin = { macKey, secret, queue, now throws(SecureChannelFailure) in
      try DeviceHandshake(
        deviceKey: key, macKey: macKey, secret: secret, queue: queue, now: now)
    }
  }

  func handshake(
    with macKey: PeerPublicKey, by secret: RegistrationSecret, queue: DispatchQueue,
    now: @escaping Now
  ) throws(SecureChannelFailure) -> DeviceHandshake {
    try begin(macKey, secret, queue, now)
  }
}

public struct KeyAccess: Sendable {
  public static let always = KeyAccess(isAllowed: { true }, changes: { AsyncStream { _ in } })

  let isAllowed: @MainActor @Sendable () -> Bool
  let changes: @MainActor @Sendable () -> AsyncStream<Void>

  public init(
    isAllowed: @escaping @MainActor @Sendable () -> Bool,
    changes: @escaping @MainActor @Sendable () -> AsyncStream<Void>
  ) {
    self.isAllowed = isAllowed
    self.changes = changes
  }

  @MainActor func wait() async {
    let changes = changes()
    if isAllowed() { return }
    for await _ in changes where isAllowed() { return }
  }
}
