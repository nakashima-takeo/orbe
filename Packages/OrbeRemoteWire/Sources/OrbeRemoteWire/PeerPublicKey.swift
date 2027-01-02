import CryptoKit
import Foundation

public struct PeerPublicKey: Sendable {
  let key: P256.KeyAgreement.PublicKey

  public init(_ key: P256.KeyAgreement.PublicKey) {
    self.key = key
  }

  // 曲線上に無い点を固定の鍵と掛け合わせると、秘密鍵が漏れる。CryptoKit が無効な点を断ることは文書に無いので、x 座標から作り直した点とも比べる。
  public init?(x963Representation bytes: Data) {
    guard bytes.count == 65, bytes.first == 0x04, let last = bytes.last else { return nil }
    let compressed = Data([last.isMultiple(of: 2) ? 0x02 : 0x03]) + bytes.dropFirst().prefix(32)
    self.init(compressedRepresentation: compressed)
    guard x963Representation == bytes else { return nil }
  }

  public init?(compressedRepresentation bytes: Data) {
    guard let key = try? P256.KeyAgreement.PublicKey(compressedRepresentation: bytes) else {
      return nil
    }
    self.key = key
  }

  public var x963Representation: Data { key.x963Representation }
  public var compressedRepresentation: Data { key.compressedRepresentation }
}

extension PeerPublicKey: Equatable {
  public static func == (one: PeerPublicKey, other: PeerPublicKey) -> Bool {
    one.x963Representation == other.x963Representation
  }
}

extension PeerPublicKey: Codable {
  public init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()
    guard let key = Self(compressedRepresentation: try container.decode(Data.self)) else {
      throw DecodingError.dataCorruptedError(in: container, debugDescription: "invalid public key")
    }
    self = key
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(compressedRepresentation)
  }
}
