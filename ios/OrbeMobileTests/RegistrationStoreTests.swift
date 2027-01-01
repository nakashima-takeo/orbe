import CryptoKit
import Foundation
import OrbeRemoteClient
import Testing

@testable import OrbeMobile

struct RegistrationStoreTests {
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let mac = RegisteredMac(
    id: UUID(), name: "MacBook Pro", host: "fd7a:115c:a1e0::1", port: 47_100, macKey: Data([1]))

  @Test("鍵は登録を送る前に保存し、登録し直しでも同じ鍵が残り、解除すると消える") func keepsKeyForMac() throws {
    var store = RegistrationStore(folder: folder)
    try store.save(key: Data([7]), for: mac.id)
    #expect(RegistrationStore(folder: folder).key(for: mac.id) == Data([7]))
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

  @Test("保存した鍵で署名でき、公開鍵で検証できる", .enabled(if: SecureEnclave.isAvailable))
  func restoresSecureEnclaveKey() throws {
    let data = try DeviceKey.makeInSecureEnclave()
    let message = Data("確認".utf8)
    let signature = try DeviceKey(inSecureEnclave: data).sign(message)
    let publicKey = try P256.Signing.PublicKey(
      compressedRepresentation: DeviceKey(inSecureEnclave: data).publicKey)
    #expect(
      publicKey.isValidSignature(
        try P256.Signing.ECDSASignature(rawRepresentation: signature), for: message))
  }
}
