import CryptoKit
import Foundation
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class RemoteRegistrationTests: OrbeTestCase {
  func makeMac(directory: URL = TestScratch.caseDir) -> RemoteMac {
    let mac = RemoteMac(directory: directory)
    addTeardownBlock { @MainActor in mac.stop() }
    return mac
  }

  func ended(_ mac: RemoteMac) -> RemoteAccess.RegistrationEnd? {
    guard case .ended(let end) = mac.access.registration else { return nil }
    return end
  }

  func testNothingIsSavedUntilTheUserApprovesTheSameNumber() throws {
    let mac = makeMac()
    let info = try mac.offer()
    let proposal = try mac.propose(with: info)
    XCTAssertEqual(proposal.code.digits.count, 6)
    XCTAssertEqual(mac.pending?.candidate?.code, proposal.code)
    XCTAssertEqual(mac.file.read(macId: info.macId).devices.count, 0)
    XCTAssertEqual(mac.connectionCount, 0, "承認の前に、操作の入口に届いた")
    try mac.pass(60, keeping: proposal.wire)

    try mac.approve()
    let _: HelloReply = try proposal.wire.nextReply()
    XCTAssertEqual(
      mac.file.read(macId: info.macId).devices.map(\.deviceKey), [proposal.device.publicKey])
    XCTAssertNil(mac.access.offer, "登録が済んだら忘れる")
    try mac.connect(proposal.device, by: info.secret).waitForDisconnect()
    _ = try mac.signIn(proposal.device)
  }

  func testTheValuesOfARegistrationAreCheckedExactly() throws {
    let mac = makeMac()
    let info = try mac.offer()
    for count in [31, 33] {
      let wire = try mac.connect(RemoteDevice(), by: info.secret, macKey: info.macKey)
      _ = try wire.secure()
      try wire.send("register", RegistrationRequest(name: "iPhone", commit: Data(count: count)))
      wire.waitForDisconnect()
    }
    for change in [{ _ in .remoteNonce() }, { $0.dropLast() }, { $0 + [0] }] as [(Data) -> Data] {
      let info = try mac.offer()
      let opening = try mac.begin(RemoteDevice(), with: info)
      let nonce = try mac.reveal(opening).nonce
      try opening.wire.send("confirm", RegistrationNonce(nonce: change(nonce)))
      opening.wire.waitForDisconnect()
    }
    XCTAssertNil(mac.pending?.candidate)
  }

  func testAStepIsAcceptedOnlyOnceForEachConnection() throws {
    let mac = makeMac()
    let info = try mac.offer()
    let opening = try mac.begin(RemoteDevice(), with: info)
    _ = try mac.reveal(opening)
    try opening.wire.send(
      "register", RegistrationRequest(name: "iPhone", commit: opening.confirmation.commit))
    opening.wire.waitForDisconnect()

    let proposal = try mac.propose(with: info)
    try proposal.wire.send("confirm", RegistrationNonce(nonce: .remoteNonce()))
    proposal.wire.waitForDisconnect()
    XCTAssertEqual(mac.pending?.candidate?.code, proposal.code)
    let steps: [(String, any Encodable)] = [
      ("register", RegistrationRequest(name: "iPhone", commit: Data(count: 32))),
      ("confirm", RegistrationNonce(nonce: .remoteNonce())),
    ]
    for (method, params) in steps {
      let wire = try mac.dial(proposal.device)
      _ = try wire.secure()
      try wire.send(method, params)
      wire.waitForDisconnect()
    }
    XCTAssertEqual(mac.pending?.candidate?.code, proposal.code)
  }

  func testNoMoreThanThreeNoncesAreGivenForAnInfo() throws {
    let mac = makeMac()
    let info = try mac.offer()
    var nonces: Set<Data> = []
    for _ in 0..<3 {
      let wire = try mac.begin(RemoteDevice(), with: info).wire
      let answer: RegistrationReply = try wire.nextReply()
      XCTAssertEqual(answer.nonce.count, 32)
      nonces.insert(answer.nonce)
      let other = try mac.begin(RemoteDevice(), with: info).wire
      other.isRefused(with: -32013, "枠は 1 つ")
      other.waitForDisconnect()
      wire.teardown()
      pumpMain(until: { mac.pending == nil }, "枠が空かない")
    }
    XCTAssertEqual(nonces.count, 3)
    let wire = try mac.begin(RemoteDevice(), with: info).wire
    wire.isRefused(with: -32012)
    wire.waitForDisconnect()
    XCTAssertEqual(ended(mac), .triedTooOften)
  }

  func testAfterTheNumberAppearsNoOtherDeviceTakesItsPlace() throws {
    let mac = makeMac()
    let info = try mac.offer()
    let proposal = try mac.propose(with: info)
    proposal.wire.teardown()
    for _ in 0..<4 {
      pumpMain(until: { mac.pending?.visitor == nil }, "切断に気づかない")
      let wire = try mac.begin(RemoteDevice(name: "iPad"), with: info).wire
      wire.isRefused(with: -32013)
      wire.waitForDisconnect()
    }
    XCTAssertEqual(mac.pending?.candidate?.code, proposal.code)
    try mac.approve()
    XCTAssertEqual(mac.access.devices.map(\.deviceKey), [proposal.device.publicKey])
    try mac.signIn(proposal.device).accepts("list_tabs")
  }

  func testTheSameDeviceMayStartOverAndOnlyTheNewNumberIsApproved() throws {
    let mac = makeMac()
    let info = try mac.offer()
    let device = RemoteDevice()
    let first = try mac.propose(device, with: info)
    let shown = try XCTUnwrap(mac.pending?.candidate)
    let second = try mac.propose(device, with: info)
    first.wire.waitForDisconnect()
    XCTAssertNotEqual(first.device.linkSecret, second.device.linkSecret)
    mac.access.approve(shown)
    XCTAssertTrue(mac.access.devices.isEmpty, "消えた番号で登録した")
    mac.access.decline(shown)
    XCTAssertNotNil(mac.pending)
    try mac.approve()
    let _: HelloReply = try second.wire.nextReply()
    try mac.dial(first.device).waitForDisconnect()
  }

  func testTheNumberStaysWhileTheDeviceConnectsAgain() throws {
    let mac = makeMac()
    let proposal = try mac.propose(with: mac.offer())
    proposal.wire.teardown()
    for _ in 0..<4 {
      pumpMain(until: { mac.pending?.visitor == nil }, "切断に気づかない")
      let wire = try mac.dial(proposal.device)
      _ = try wire.secure()
      try wire.send("hello", [String: String]())
      pumpMain(until: { mac.pending?.visitor != nil }, "つなぎ直せない")
      XCTAssertEqual(mac.pending?.candidate?.code, proposal.code)
      wire.teardown()
    }
    pumpMain(until: { mac.pending?.visitor == nil }, "切断に気づかない")
    let waiting = try mac.dial(proposal.device)
    _ = try waiting.secure()
    try waiting.send("hello", [String: String]())
    pumpMain(until: { mac.pending?.visitor != nil }, "つなぎ直せない")
    try mac.pass(60, keeping: waiting)
    try mac.approve()
    let _: HelloReply = try waiting.nextReply()
    try waiting.accepts("list_tabs")
  }

  func testADeviceThatFinishedTheHandshakeCannotUseAnInfoThatIsNoLongerShown() throws {
    let mac = makeMac()
    let info = try mac.offer()
    let late = try (0..<2).map { _ in
      let wire = try mac.connect(RemoteDevice(), by: info.secret, macKey: info.macKey)
      _ = try wire.secure()
      return wire
    }
    pumpMain(until: { mac.access.visitors.filter { $0.session != nil }.count == 2 }, "受け付けない")
    let proposal = try mac.propose(with: info)
    try mac.approve()
    let request = RegistrationRequest(name: "iPad", commit: Data(count: 32))
    try late[0].refuses("register", request, with: -32013, "登録は 1 台だけ")
    _ = try mac.offer()
    try late[1].refuses("register", request, with: -32012, "前に表示した登録の情報が使える")
    XCTAssertNil(mac.pending)
    XCTAssertEqual(mac.access.devices.map(\.deviceKey), [proposal.device.publicKey])
  }

  func testAnExpiredInfoIsUselessEvenBeforeTheTimerRuns() throws {
    let mac = makeMac()
    _ = try mac.register()
    var onExpiry: () -> Void = {}
    _ = mac.clock.makeTimers().clock.schedule(
      mac.clock.timerNow + RegistrationOffer.lifetime, .main
    ) { onExpiry() }
    let info = try mac.offer()
    let proposal = try mac.propose(with: info)
    let shown = try XCTUnwrap(mac.pending?.candidate)
    let linkSecret = try XCTUnwrap(proposal.device.linkSecret)
    onExpiry = {
      XCTAssertNotNil(mac.access.offer, "前提: 期限の処理は、まだ動いていない")
      mac.access.approve(shown)
      for secret in [info.secret, linkSecret] {
        XCTAssertNil(mac.access.expectedPeers.peer(for: secret.registrationId))
      }
    }
    mac.clock.advance(by: RegistrationOffer.lifetime)
    XCTAssertEqual(mac.access.devices.count, 1)
  }

  func testTheDeviceIsToldWhyTheRegistrationEnded() throws {
    let mac = makeMac()
    // 登録が 1 台も無いと待ち受けをやめるので、無効になった情報でつなぐことを試せない。
    _ = try mac.register()
    let ends: [(Int, (RemoteMac, RemoteMac.Proposal) throws -> Void)] = [
      (-32012, { try $0.pass(RegistrationOffer.lifetime, keeping: $1.wire) }),
      (-32012, { mac, _ in mac.access.closeRegistration() }),
      (-32012, { mac, _ in _ = try mac.offer() }),
      (-32014, { mac, _ in mac.access.decline(try XCTUnwrap(mac.pending?.candidate)) }),
    ]
    for (code, end) in ends {
      let info = try mac.offer()
      let proposal = try mac.propose(with: info)
      try end(mac, proposal)
      proposal.wire.isRefused(with: code)
      proposal.wire.waitForDisconnect()
      XCTAssertNil(mac.pending)
      XCTAssertEqual(mac.access.devices.count, 1)
      try mac.connect(proposal.device, by: info.secret, macKey: info.macKey).waitForDisconnect()
    }
    let proposal = try mac.propose(with: mac.offer())
    mac.access.setEnabled(false)
    proposal.wire.waitForDisconnect()
    XCTAssertNil(mac.access.offer)
  }

  func testAFailureToSaveKeepsTheOldRegistrationAndItsConnection() throws {
    let mac = makeMac()
    let old = try mac.register()
    let wire = try mac.signIn(old)
    let info = try mac.offer()
    let proposal = try mac.propose(old, with: info)
    XCTAssertEqual(chmod(TestScratch.caseDir.path, 0o500), 0)
    try mac.approve()
    XCTAssertEqual(chmod(TestScratch.caseDir.path, 0o700), 0)
    proposal.wire.isRefused(with: -32000)
    proposal.wire.waitForDisconnect()
    try wire.accepts("list_tabs")

    try mac.begin(RemoteDevice(name: "iPad"), with: info).wire
      .isRefused(with: -32013, "番号を出した登録の情報を、ほかのデバイスが使える")
    try mac.propose(old, with: info).wire.teardown()
    pumpMain(until: { mac.pending?.visitor == nil }, "切断に気づかない")
    try mac.approve()
    wire.waitForDisconnect()
    XCTAssertEqual(mac.access.devices.count, 1)
  }

  func testRegisteringAgainRenewsTheSameDeviceAndKeepsItsDestination() throws {
    let mac = makeMac()
    var device = try mac.register()
    try mac.signIn(device).accepts("register_push", device.pushDestination())
    device.name = "書斎の iPhone"
    let renewed = try mac.register(device)
    XCTAssertEqual(mac.access.devices.map(\.name), ["書斎の iPhone"])
    XCTAssertEqual(mac.access.devices.first?.push?.destination, device.pushDestination())
    XCTAssertNotEqual(renewed.linkSecret, device.linkSecret)
    try mac.dial(device).waitForDisconnect()
    _ = try mac.signIn(renewed)
  }

  func testAnUnusableNameIsRefusedAndNeverShown() throws {
    let mac = makeMac()
    let info = try mac.offer()
    for name in ["", " \n", "\u{1}\u{202E}", String(repeating: "あ", count: 65)] {
      let wire = try mac.begin(RemoteDevice(name: name), with: info).wire
      wire.isRefused(with: -32602, name)
      wire.waitForDisconnect()
    }
    let name = "i\u{1}" + String(repeating: "あ", count: 63)
    let proposal = try mac.propose(RemoteDevice(name: name), with: info)
    try mac.approve()
    let _: HelloReply = try proposal.wire.nextReply()
    XCTAssertEqual(mac.access.devices.map(\.name), ["i" + String(repeating: "あ", count: 63)])
  }

  func testSomeoneWhoPassesTheNoncesAlongShowsDifferentNumbers() throws {
    let mac = makeMac()
    let info = try mac.offer()
    let deceived = try SecurePair()
    let confirmation = try XCTUnwrap(DeviceConfirmation(deceived.device.session))
    let wire = try mac.connect(RemoteDevice(), by: info.secret, macKey: info.macKey)
    let linkSecret = try XCTUnwrap(wire.secure().linkSecret)
    try wire.send("register", RegistrationRequest(name: "iPhone", commit: confirmation.commit))
    let (nonce, shown) = try mac.reveal(
      .init(wire: wire, confirmation: confirmation, linkSecret: linkSecret))
    try wire.send("confirm", RegistrationNonce(nonce: nonce))
    pumpMain(until: { mac.pending?.candidate != nil }, "番号が出ない")
    XCTAssertNotEqual(mac.pending?.candidate?.code, shown)
  }

  func testTwoMacsKeepTheirOwnRegistrationOfADevice() throws {
    let folders = try ["a", "b"].map { name in
      let folder = TestScratch.caseDir.appendingPathComponent(name)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      return folder
    }
    let macs = folders.map { makeMac(directory: $0) }
    let onFirst = try macs[0].register()
    let onSecond = try macs[1].register(onFirst)
    XCTAssertNotEqual(onFirst.info?.macId, onSecond.info?.macId)
    macs[0].access.remove(onFirst.publicKey)
    try macs[1].signIn(onSecond).accepts("list_tabs")
  }
}
