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
  var presharedKey: SymmetricKey { derive("psk", length: 32) }

  // URL は、登録の情報に載せた文字列のまま使う。整えると、両側の値が合わなくなる。
  public func relayToken(for relay: URL) -> Data {
    derive("relay\0\(relay.absoluteString)", length: 32).withUnsafeBytes { Data($0) }
  }

  private func derive(_ name: String, length: Int) -> SymmetricKey {
    HKDF<SHA256>.deriveKey(
      inputKeyMaterial: key, info: Data("orbe-remote-1 \(name)".utf8), outputByteCount: length)
  }
}

extension RegistrationSecret: SecretHolding {}

// 保存してよいのは、登録の後の接続に使う値だけ。
extension RegistrationSecret: Codable {
  public init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()
    guard let secret = Self(try container.decode(Data.self), for: .link) else {
      throw DecodingError.dataCorruptedError(in: container, debugDescription: "invalid length")
    }
    self = secret
  }

  public func encode(to encoder: any Encoder) throws {
    guard use == .link else {
      throw EncodingError.invalidValue(
        self, .init(codingPath: encoder.codingPath, debugDescription: "not a link secret"))
    }
    var container = encoder.singleValueContainer()
    try container.encode(bytes)
  }
}
