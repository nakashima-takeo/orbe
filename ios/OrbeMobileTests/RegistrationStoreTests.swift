import CryptoKit
import Foundation
import OrbeRemoteClient
import OrbeRemoteWire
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

  @Test("宛先は、中継の URL か、Tailscale のアドレスとポートの一方だけを保存する") func keepsOneEndpoint() throws {
    let relay = try #require(URL(string: "https://relay.example"))
    let endpoints: [(RemoteEndpoint, Set<String>)] = [
      (mac.endpoint, ["host", "port"]), (.relay(relay), ["relay"]),
    ]
    for (endpoint, keys) in endpoints {
      var store = RegistrationStore(folder: folder)
      var mac = mac
      mac.endpoint = endpoint
      try store.save(key: Data([7]), for: mac.id)
      try store.save(mac)
      #expect(RegistrationStore(folder: folder)[mac.id]?.mac == mac)
      let data = try Data(contentsOf: folder.appending(path: "registrations.json"))
      let entries = try #require(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
      let saved = try #require(entries.first?["mac"] as? [String: Any])
      #expect(Set(saved.keys).intersection(["host", "port", "relay"]) == keys)
    }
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
