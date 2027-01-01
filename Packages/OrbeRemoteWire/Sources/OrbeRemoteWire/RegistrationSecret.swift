import CryptoKit
import Foundation

public struct RegistrationSecret: Equatable, Sendable {
  public enum Use: Sendable {
    case registration
    case link
  }

  private static let length = 32

  public let use: Use
  private let key: SymmetricKey

  public init() {
    self.init(SymmetricKey(size: .bits256), for: .registration)
  }

  public init?(_ bytes: Data, for use: Use) {
    guard bytes.count == Self.length else { return nil }
    self.init(SymmetricKey(data: bytes), for: use)
  }

  init(_ key: SymmetricKey, for use: Use) {
    self.use = use
    self.key = key
  }

  public var bytes: Data { key.withUnsafeBytes { Data($0) } }
  public var registrationId: Data { derive("id", length: 16).withUnsafeBytes { Data($0) } }
  public var relayToken: Data { derive("relay", length: 32).withUnsafeBytes { Data($0) } }
  var presharedKey: SymmetricKey { derive("psk", length: 32) }

  private func derive(_ name: String, length: Int) -> SymmetricKey {
    HKDF<SHA256>.deriveKey(
      inputKeyMaterial: key, info: Data("orbe-remote-1 \(name)".utf8), outputByteCount: length)
  }
}

extension RegistrationSecret: SecretHolding {}
