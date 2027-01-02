import CryptoKit
import Foundation
import OrbeRemoteClient
import Testing

@testable import OrbeMobile

struct RegistrationStoreTests {
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let mac = RegisteredMac.sample()

  @Test("鍵は登録を送る前に保存し、登録し直しでも同じ鍵が残り、解除すると消える") func keepsKeyForMac() throws {
    var store = RegistrationStore(folder: folder)
    try store.save(key: Data([7]), for: mac.id)
    #expect(RegistrationStore(folder: folder)[mac.id]?.key == Data([7]))
    #expect(RegistrationStore(folder: folder).entries.compactMap(\.mac).isEmpty)
    try store.save(mac)
    var renamed = mac
    renamed.name = "書斎の Mac"
    try store.save(renamed)
    let restored = RegistrationStore(folder: folder)
    #expect(restored.entries == [.init(id: mac.id, key: Data([7]), mac: renamed)])
    try store.remove(mac.id)
    #expect(RegistrationStore(folder: folder).entries.isEmpty)
  }

  @Test("登録の情報は、バックアップの対象にしない") func isExcludedFromBackup() throws {
    var store = RegistrationStore(folder: folder)
    try store.save(key: Data([7]), for: mac.id)
    let values = try folder.resourceValues(forKeys: [.isExcludedFromBackupKey])
    #expect(values.isExcludedFromBackup == true)
  }

  @Test("乱数を明かした回数は、登録する前から残り、登録しても消えない") func keepsReveals() throws {
    var store = RegistrationStore(folder: folder)
    let reveals = try RevealCount.sample(2)
    #expect(throws: CocoaError.self) { try store.save(reveals, for: mac.id) }
    try store.save(key: Data([7]), for: mac.id)
    try store.save(reveals, for: mac.id)
    try store.save(mac)
    try store.save(key: Data([8]), for: mac.id)
    #expect(
      RegistrationStore(folder: folder).entries == [
        .init(id: mac.id, key: Data([8]), mac: mac, reveals: reveals)
      ])
  }

  @Test("保存した鍵を読み直しても、同じ鍵で鍵交換できる", .enabled(if: SecureEnclave.isAvailable))
  func restoresSecureEnclaveKey() throws {
    let data = try DeviceKey.makeInSecureEnclave()
    let keys = try (0..<2).map { _ in
      try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: data)
    }
    let peer = P256.KeyAgreement.PrivateKey()
    let expected = try peer.sharedSecretFromKeyAgreement(with: keys[0].publicKey)
    #expect(try keys[1].sharedSecretFromKeyAgreement(with: peer.publicKey) == expected)
    _ = try DeviceKey(inSecureEnclave: data)
  }
}
