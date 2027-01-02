import CryptoKit
import Foundation
import OrbeRemoteWire

enum MacKey {
  case secureEnclave(SecureEnclave.P256.KeyAgreement.PrivateKey)
  case file(P256.KeyAgreement.PrivateKey)

  static func make() throws -> MacKey {
    guard SecureEnclave.isAvailable else { return .file(P256.KeyAgreement.PrivateKey()) }
    var error: Unmanaged<CFError>?
    guard
      let access = SecAccessControlCreateWithFlags(
        nil, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, .privateKeyUsage, &error)
    else { throw error?.takeRetainedValue() ?? CocoaError(.featureUnsupported) }
    return .secureEnclave(try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access))
  }

  var publicKey: PeerPublicKey {
    switch self {
    case .secureEnclave(let key): PeerPublicKey(key.publicKey)
    case .file(let key): PeerPublicKey(key.publicKey)
    }
  }

  // Secure Enclave の鍵は、使えなくなっていても読み込みに成功する。
  func check() throws {
    let other = P256.KeyAgreement.PrivateKey().publicKey
    switch self {
    case .secureEnclave(let key): _ = try key.sharedSecretFromKeyAgreement(with: other)
    case .file(let key): _ = try key.sharedSecretFromKeyAgreement(with: other)
    }
  }

  func handshake(
    expecting peer: @escaping (Data) -> ExpectedPeer?, queue: DispatchQueue, clock: RemoteClock
  ) -> MacHandshake {
    let now = { clock.now }
    return switch self {
    case .secureEnclave(let key):
      MacHandshake(macKey: key, expecting: peer, queue: queue, now: now)
    case .file(let key): MacHandshake(macKey: key, expecting: peer, queue: queue, now: now)
    }
  }
}

extension MacKey: Codable {
  private enum Kind: String, Codable {
    case secureEnclave
    case file
  }

  private enum CodingKeys: CodingKey {
    case kind
    case data
  }

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let data = try container.decode(Data.self, forKey: .data)
    self =
      switch try container.decode(Kind.self, forKey: .kind) {
      case .secureEnclave: .secureEnclave(try .init(dataRepresentation: data))
      case .file: .file(try .init(rawRepresentation: data))
      }
  }

  func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .secureEnclave(let key):
      try container.encode(Kind.secureEnclave, forKey: .kind)
      try container.encode(key.dataRepresentation, forKey: .data)
    case .file(let key):
      try container.encode(Kind.file, forKey: .kind)
      try container.encode(key.rawRepresentation, forKey: .data)
    }
  }
}

extension MacKey: SecretHolding {}
