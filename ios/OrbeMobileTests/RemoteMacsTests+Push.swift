import Foundation
import OrbeRemoteWire
import Testing

@testable import OrbeMobile

extension RemoteMacsTests {
  func destination(_ token: String, for mac: Mac.ID) throws -> PushDestination {
    PushDestination(
      token: token, environment: .development,
      encryptionKey: try #require(pushKeys[mac]).publicKey.compressedRepresentation)
  }

  @Test("通知の宛先は、Mac ごとの鍵と組にして、後から登録した Mac にも渡し、宛先が変わっても鍵は替えない")
  func pairsPushTokenWithKeys() async throws {
    let link = FakeLink(mac)
    let added = FakeLink(.sample("書斎の Mac"))
    let macs = try makeMacs(link, registering: added)
    macs.receive(pushToken: "a1b2")
    try await macs.register(registration(of: added.mac), deviceName: "iPhone")
    #expect(link.pushDestination == (try destination("a1b2", for: mac.id)))
    #expect(added.pushDestination == (try destination("a1b2", for: added.mac.id)))
    #expect(link.pushDestination?.encryptionKey != added.pushDestination?.encryptionKey)

    let key = try #require(pushKeys[mac.id]).rawRepresentation
    macs.receive(pushToken: "c3d4")
    #expect(link.pushDestination == (try destination("c3d4", for: mac.id)))
    #expect(pushKeys[mac.id]?.rawRepresentation == key)
  }

  @Test("復号の鍵を今は読めないとき、新しい鍵に替えず、読めるようになってから宛先を渡す") func keepsUnreadablePushKey() throws {
    let link = FakeLink(mac)
    let macs = try makeMacs(link)
    let key = PushKeys.Key()
    pushKeys[mac.id] = key
    pushKeys.isLocked = true
    macs.receive(pushToken: "a1b2")
    #expect(link.pushDestination == nil)
    #expect(pushKeys[mac.id]?.rawRepresentation == key.rawRepresentation)
    pushKeys.isLocked = false
    macs.receive(pushToken: "a1b2")
    #expect(link.pushDestination?.encryptionKey == key.publicKey.compressedRepresentation)
  }

  @Test("登録を解除すると、解除が Mac に届かなくても復号の鍵を消し、解除を保存できなければ残す")
  func removesPushKey() async throws {
    let link = FakeLink(mac)
    link.unregisters = false
    let macs = try makeMacs(link)
    macs.receive(pushToken: "a1b2")
    let files = FileManager.default
    try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
    #expect(await macs.unregister(mac.id) == .notSaved)
    #expect(pushKeys[mac.id] != nil)
    try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
    #expect(await macs.unregister(mac.id) == .unconfirmed)
    #expect(pushKeys[mac.id] == nil)
  }

  @Test("登録解除の応答を待つ間に同じ Mac を再登録した場合は、新しい接続と通知の復号の鍵を保つ")
  func keepsPushKeyAfterRegistrationDuringRemoval() async throws {
    let link = FakeLink(mac)
    let replacement = FakeLink(mac)
    let macs = try makeMacs(link, registering: replacement)
    macs.receive(pushToken: "a1b2")
    link.isSilent = true
    defer { link.isSilent = false }
    let removal = Task.immediate { await macs.unregister(mac.id) }
    try await macs.register(registration(of: mac), deviceName: "iPhone")
    link.isSilent = false
    #expect(await removal.value == .confirmed)
    #expect(macs.all.map(\.id) == [mac.id])
    #expect(replacement.pushDestination == (try destination("a1b2", for: mac.id)))
  }
}
