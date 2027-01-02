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
    let macs = try makeMacs(link, registering: FakeRegistration(.success(added)))
    macs.receive(pushToken: "a1b2")
    #expect(try await register(added.mac, in: macs) == nil)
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
}
