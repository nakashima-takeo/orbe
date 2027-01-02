import Foundation
import OrbeRemoteClient
import OrbeRemoteWire
import Testing

@testable import OrbeMobile

extension RemoteMacsTests {
  @Test("登録し直すと、同じ鍵のまま前の接続を閉じて置き換え、応答を待っていた指示は送り直さずに会話の確認を求める")
  func replacesRegistration() async throws {
    let old = FakeLink(mac, tabs: [.row("idle")])
    old.isSilent = true
    var moved = mac
    moved.name = "書斎の Mac"
    let new = FakeLink(moved, tabs: [.row("idle")])
    let macs = try makeMacs(old, registering: FakeRegistration(.success(new)))
    macs.resume()
    let instruction = Task {
      await failure { () throws(Failure) in
        try await macs.instruct(tab, "続けて", attempt: UUID())
      }
    }
    await wait { old.unanswered == 1 }
    #expect(try await register(moved, in: macs) == nil)
    #expect(Set(keys.used) == [Data([7])])
    #expect(macs.all.map(\.name) == ["書斎の Mac"])
    #expect(
      RegistrationStore(folder: folder).entries == [
        .init(id: mac.id, key: Data([7]), mac: moved)
      ])
    try #require(old.isClosed)
    #expect(await instruction.value == .unconfirmed)
    #expect(new.instructions.isEmpty)
  }

  @Test("登録を保ったまま宛先だけが替わると、前の接続を閉じて新しい宛先を保存し、登録し直しとは分けて返す")
  func changesEndpoint() async throws {
    let old = FakeLink(mac)
    var moved = mac
    moved.endpoint = .relay(try #require(URL(string: "https://relay.example.com")))
    let macs = try makeMacs(old, registering: FakeRegistration(.success(FakeLink(moved))))
    let code = try registration(of: moved)
    #expect(try await macs.register(code, deviceName: "iPhone") == .endpointChanged)
    #expect(keys.known == [mac])
    #expect(old.isClosed)
    #expect(RegistrationStore(folder: folder).entries.map(\.mac) == [moved])

    let renewed = FakeLink(
      RegisteredMac(
        id: mac.id, name: mac.name, endpoint: mac.endpoint, macKey: mac.macKey,
        linkSecret: .link()))
    let other = RemoteMacs(
      folder: folder,
      links: makeLinks(FakeLink(moved), registering: FakeRegistration(.success(renewed))),
      pushKeys: pushKeys.keys)
    #expect(try await other.register(registration(of: mac), deviceName: "iPhone") == .registered)
  }

  @Test("最後に登録したときの iPhone の名前を、登録を解除した後も覚える") func remembersDeviceName() async throws {
    let macs = RemoteMacs(
      folder: folder, links: makeLinks(FakeLink(mac)), pushKeys: pushKeys.keys)
    #expect(macs.deviceName == nil)
    _ = try await macs.register(registration(of: mac), deviceName: "書斎の iPhone")
    #expect(macs.deviceName == "書斎の iPhone")
    _ = await macs.unregister(mac.id)
    #expect(
      RemoteMacs(folder: folder, links: makeLinks(FakeLink(mac)), pushKeys: pushKeys.keys)
        .deviceName == "書斎の iPhone")
  }

  @Test("番号を認めるまでは一覧に加えず保存もせず、途中でやめても、次の登録に、鍵と、乱数を明かした回数を引き継ぐ") func savesOnlyAgreedRegistration()
    async throws
  {
    let link = FakeLink(mac)
    let asking = FakeRegistration(showing: "412903")
    asking.reveals = try .sample(1)
    let first = RemoteMacs(
      folder: folder, links: makeLinks(link, registering: asking), pushKeys: pushKeys.keys)
    first.receive(pushToken: "a1b2")
    let registering = Task { try await register(mac, in: first) }
    await wait { first.confirmation == Registration.Confirmation(number: "412903") }
    first.accept(Registration.Confirmation(number: "000000"))
    #expect(first.confirmation?.isAccepted == false)
    first.accept(Registration.Confirmation(number: "412903"))
    #expect(first.confirmation?.isAccepted == true)
    #expect(first.all.isEmpty)
    #expect(RegistrationStore(folder: folder).entries.compactMap(\.mac).isEmpty)
    #expect(link.pushDestination == nil)
    first.cancelRegistration()
    #expect(try await registering.value == .cancelled)
    #expect(first.confirmation == nil)

    let second = RemoteMacs(folder: folder, links: makeLinks(link), pushKeys: pushKeys.keys)
    #expect(second.all.isEmpty)
    #expect(try await register(mac, in: second) == nil)
    #expect(second.all.map(\.id) == [mac.id])
    #expect(keys.used.count == 2)
    #expect(Set(keys.used).count == 1)
    #expect(keys.reveals == [nil, asking.reveals])
  }

  @Test("番号が違うと答えると、何も保存せずに終える") func savesNothingAfterRejection() async throws {
    let asking = FakeRegistration(showing: "412903")
    let macs = RemoteMacs(
      folder: folder, links: makeLinks(FakeLink(mac), registering: asking),
      pushKeys: pushKeys.keys)
    let registering = Task { try await register(mac, in: macs) }
    await wait { macs.confirmation != nil }
    await macs.reject(try #require(macs.confirmation))
    #expect(try await registering.value == .rejected)
    #expect(macs.all.isEmpty)
    #expect(RegistrationStore(folder: folder).entries.compactMap(\.mac).isEmpty)
  }

  @Test("QR コードの内容が Mac の情報と一致しないと、何も保存せず、前の登録と接続を残す")
  func keepsRegistrationAfterInfoMismatch() async throws {
    let link = FakeLink(mac)
    let macs = try makeMacs(link, registering: FakeRegistration(.failure(.infoMismatch)))
    var replaced = mac
    replaced.name = "書斎の Mac"
    #expect(try await register(replaced, in: macs) == .infoMismatch)
    #expect(!link.isClosed)
    #expect(macs.all.map(\.name) == [mac.name])
    #expect(
      RegistrationStore(folder: folder).entries == [.init(id: mac.id, key: Data([7]), mac: mac)])
  }

  @Test("番号が出ている間にバックグラウンドへ回ると、待たずに切り、戻ると続ける") func suspendsRegistration() async throws {
    let asking = FakeRegistration(showing: "412903")
    let macs = try makeMacs(FakeLink(mac), registering: asking)
    macs.resume()
    let registering = Task { try await register(mac, in: macs) }
    await wait { macs.confirmation != nil }
    await macs.suspend()
    #expect(!asking.isActive)
    macs.resume()
    #expect(asking.isActive)
    asking.end(.success(FakeLink(mac)))
    #expect(try await registering.value == nil)
  }

  @Test("登録済みの Mac の鍵が変わっていると、登録の前に、前の名前で知らせる") func warnsChangedKey() throws {
    let macs = try makeMacs(FakeLink(mac))
    #expect(
      try macs.registration(from: registration(of: mac).code).macWithChangedKey == nil)
    var impostor = RegisteredMac.sample("問題ありません")
    impostor = RegisteredMac(
      id: mac.id, name: impostor.name, endpoint: mac.endpoint, macKey: impostor.macKey,
      linkSecret: impostor.linkSecret)
    #expect(
      try macs.registration(from: registration(of: impostor).code).macWithChangedKey == mac.name)
  }

  @Test("前に登録した名前があっても、Mac の鍵が変わっていると、登録も接続先の変更も自動では始めず、確認の画面で止まる")
  func stopsAtChangedKey() async throws {
    var store = RegistrationStore(folder: folder)
    try store.save(deviceName: "iPhone")
    let link = FakeLink(mac)
    var moved = mac
    moved.endpoint = .relay(try #require(URL(string: "https://relay.example.com")))
    let macs = try makeMacs(link, registering: FakeRegistration(.success(FakeLink(moved))))
    let state = AppState(macs: macs)
    let replaced = RegisteredMac(
      id: mac.id, name: "問題ありません", endpoint: moved.endpoint, macKey: .sample(),
      linkSecret: .link())
    let changed = try macs.registration(from: registration(of: replaced).code)
    try state.openRegistration(from: changed.code)
    #expect(await state.registerAtOnce(changed) == nil)
    #expect(keys.known.isEmpty)
    #expect(state.path == [.confirmMac(changed)])
    #expect(changed.macWithChangedKey == mac.name)
    #expect(!link.isClosed)
    #expect(RegistrationStore(folder: folder).entries.map(\.mac) == [mac])

    let same = try macs.registration(from: registration(of: moved).code)
    #expect(await state.registerAtOnce(same) == nil)
    #expect(keys.known == [mac])
    #expect(RegistrationStore(folder: folder).entries.map(\.mac) == [moved])
  }

  @Test("解除を保存できなければ、Mac に解除を送らず、接続と登録を残して、もう一度解除できる") func keepsUnsavedRemoval() async throws {
    let link = FakeLink(mac)
    let macs = try makeMacs(link)
    let files = FileManager.default
    try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
    #expect(await macs.unregister(mac.id) == .notSaved)
    #expect(!link.isClosed)
    #expect(macs.all.map(\.id) == [mac.id])
    #expect(RegistrationStore(folder: folder).entries.map(\.id) == [mac.id])
    try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
    #expect(await macs.unregister(mac.id) == .confirmed)
    #expect(link.isClosed)
    #expect(macs.all.isEmpty)
    #expect(RegistrationStore(folder: folder).entries.isEmpty)
  }
}
