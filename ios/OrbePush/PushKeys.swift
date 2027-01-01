import CryptoKit
import Foundation
import Security

struct PushKeys: Sendable {
  typealias Key = P256.KeyAgreement.PrivateKey

  var read: @Sendable (UUID) throws -> Key?
  var save: @Sendable (Key, UUID) throws -> Void
  var remove: @Sendable (UUID) -> Void

  func readOrMake(for mac: UUID) throws -> Key {
    if let key = try read(mac) { return key }
    let key = Key()
    try save(key, mac)
    return key
  }
}

extension PushKeys {
  static let keychain = PushKeys(
    read: { mac in
      var query = item(for: mac)
      query[kSecReturnData] = true
      var data: CFTypeRef?
      let status = SecItemCopyMatching(query as CFDictionary, &data)
      if status == errSecItemNotFound { return nil }
      try check(status)
      return try (data as? Data).map(Key.init(rawRepresentation:))
    },
    save: { key, mac in
      var new = item(for: mac)
      new[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
      new[kSecValueData] = key.rawRepresentation
      try check(SecItemAdd(new as CFDictionary, nil))
    },
    remove: { SecItemDelete(item(for: $0) as CFDictionary) })

  private static func item(for mac: UUID) -> [CFString: Any] {
    [
      kSecClass: kSecClassGenericPassword, kSecAttrService: "dev.orbe.ios.push",
      kSecAttrAccount: mac.uuidString,
    ]
  }

  private static func check(_ status: OSStatus) throws {
    guard status == errSecSuccess else {
      throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
    }
  }
}
