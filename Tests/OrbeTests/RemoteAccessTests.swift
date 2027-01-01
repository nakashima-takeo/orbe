import Foundation
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class RemoteAccessTests: OrbeTestCase {
  private let macId = UUID()

  private func makeMac(
    id: Result<UUID, POSIXError>? = nil,
    peers: TailnetAddress.Range = RemoteMac.loopbackRange,
    makeMacKey: @escaping () throws -> MacKey = RemoteMac.makeMacKey,
    checkMacKey: @escaping (MacKey) throws -> Void = { try $0.check() }
  ) -> RemoteMac {
    let mac = RemoteMac(
      id: id ?? .success(macId), peers: peers, makeMacKey: makeMacKey, checkMacKey: checkMacKey)
    addTeardownBlock { @MainActor in mac.stop() }
    return mac
  }

  private var savedFile: URL {
    TestScratch.caseDir.appendingPathComponent(RemoteAccessFile.name)
  }

  func testNothingListensUntilARegistrationInfoIsShown() throws {
    let mac = makeMac()
    XCTAssertFalse(mac.access.isEnabled)
    XCTAssertEqual(mac.access.status, .noDevice)
    XCTAssertFalse(mac.monitor.isWatching)
    mac.access.setEnabled(true)
    XCTAssertEqual(mac.access.status, .noDevice)

    let info = try mac.offer()
    XCTAssertEqual(mac.access.status, .listening(port: info.port))
    XCTAssertTrue((40_000...49_151).contains(info.port))
    XCTAssertTrue(TCP.isRefused(host: "127.0.0.1", port: info.port), "ほかのアドレスでは待たない")

    mac.clock.advance(by: RegistrationOffer.lifetime)
    XCTAssertEqual(mac.access.status, .noDevice)
    XCTAssertNil(mac.access.registrationInfo)
    XCTAssertTrue(TCP.isRefused(port: info.port), "登録が無いまま期限が切れたら閉じる")
  }

  func testShowingARegistrationInfoTurnsAcceptanceOnOnlyWithoutDevices() throws {
    let mac = makeMac()
    let device = try mac.register()
    let wire = try mac.signIn(device)
    let port = try XCTUnwrap(mac.port)
    mac.access.setEnabled(false)
    wire.waitForDisconnect()
    XCTAssertTrue(TCP.isRefused(port: port))
    XCTAssertFalse(mac.monitor.isWatching, "オフの間は監視しない")
    XCTAssertFalse(mac.access.canRegister)
    mac.access.offerRegistration()
    XCTAssertEqual(mac.access.status, .off)
    XCTAssertNil(mac.access.offer)

    mac.access.setEnabled(true)
    XCTAssertEqual(mac.port, port)
    try mac.signIn(device).accepts("list_tabs")
  }

  func testTheListenerFollowsTheAddress() throws {
    let mac = makeMac()
    let device = try mac.register()
    let wire = try mac.signIn(device)
    let port = try XCTUnwrap(mac.port)
    mac.monitor.change(to: nil)
    wire.waitForDisconnect()
    XCTAssertEqual(mac.access.status, .noTailnet)
    XCTAssertTrue(TCP.isRefused(port: port))
    mac.monitor.change(to: RemoteMac.loopback)
    XCTAssertEqual(mac.port, port, "番号は変わらない")
    try mac.signIn(device).accepts("list_tabs")
  }

  func testAPeerOutsideTheRangeIsCutAtOnce() throws {
    let mac = makeMac(peers: .tailscale)
    _ = try mac.offer()
    try mac.connect().waitForDisconnect()
  }

  func testAnOccupiedPortIsRetriedWithoutChangingIt() throws {
    var mac = makeMac()
    let device = try mac.register()
    let port = try XCTUnwrap(mac.port)
    mac.stop()

    let other = try RemoteListener(address: RemoteMac.loopback, port: port, reusesAddress: true)
    other.start(from: RemoteMac.loopbackRange) { close($0) }
    mac = makeMac()
    XCTAssertEqual(mac.access.status, .portInUse(port))
    other.close()
    mac.clock.advance(by: 9)
    XCTAssertEqual(mac.access.status, .portInUse(port))
    mac.clock.advance(by: 1)
    XCTAssertEqual(mac.port, port)
    try mac.signIn(device).accepts("list_tabs")
  }

  func testRegistrationsSurviveARestartInAPrivateFile() throws {
    let first = makeMac(makeMacKey: MacKey.make)
    let device = try first.register()
    let port = first.port
    first.stop()
    let mode = try FileManager.default.attributesOfItem(atPath: savedFile.path)[.posixPermissions]
    XCTAssertEqual(mode as? Int, 0o600)
    let files = try FileManager.default.contentsOfDirectory(atPath: TestScratch.caseDir.path)
    XCTAssertEqual(
      files.filter { $0.contains(RemoteAccessFile.name) }, [RemoteAccessFile.name],
      "一時ファイルを残さない")

    let second = makeMac()
    XCTAssertEqual(second.port, port)
    try second.signIn(device).accepts("list_tabs")
  }

  func testAFileOfAnotherShapeCountsAsNoRegistration() throws {
    let first = makeMac()
    _ = try first.register()
    first.stop()
    var saved = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(contentsOf: savedFile)) as? [String: Any])
    var devices = try XCTUnwrap(saved["devices"] as? [[String: Any]])
    XCTAssertNotNil(devices[0].removeValue(forKey: "linkSecret"), "前提")
    saved["devices"] = devices
    try JSONSerialization.data(withJSONObject: saved).write(to: savedFile)
    let second = makeMac()
    XCTAssertFalse(second.access.isEnabled)
    XCTAssertTrue(second.access.devices.isEmpty)
  }

  func testAKeyThatCannotBeUsedCountsAsNoRegistrationAndLeavesTheFile() throws {
    let first = makeMac()
    let device = try first.register()
    first.stop()
    let saved = try Data(contentsOf: savedFile)
    let second = makeMac(checkMacKey: { _ in throw CocoaError(.featureUnsupported) })
    XCTAssertFalse(second.access.isEnabled)
    XCTAssertTrue(second.access.devices.isEmpty)
    XCTAssertEqual(second.access.status, .noDevice)
    second.stop()
    XCTAssertEqual(try Data(contentsOf: savedFile), saved)

    let third = makeMac()
    try third.signIn(device).accepts("list_tabs")
    third.stop()
    let fourth = makeMac(checkMacKey: { _ in throw CocoaError(.featureUnsupported) })
    XCTAssertNotEqual(try fourth.offer().macKey, device.info?.macKey)
  }

  func testTheKeyOfTheMacIsRemadeOnlyWhileNoDeviceIsRegistered() throws {
    let mac = makeMac()
    let first = try mac.offer().macKey
    let device = try mac.register()
    let key = try XCTUnwrap(device.info?.macKey)
    XCTAssertNotEqual(key, first)
    XCTAssertEqual(try mac.offer().macKey, key)
    mac.access.remove(device.publicKey)
    XCTAssertNotEqual(try mac.offer().macKey, key)
  }

  func testARemovalThatCouldNotBeSavedIsSavedAtTheNextChance() throws {
    let chances: [(String, (RemoteMac) -> Void)] = [
      ("次の保存", { $0.access.setEnabled(true) }), ("終了", { $0.stop() }),
    ]
    for (label, take) in chances {
      let mac = makeMac()
      let device = try mac.register()
      XCTAssertEqual(chmod(TestScratch.caseDir.path, 0o500), 0)
      mac.access.remove(device.publicKey)
      XCTAssertEqual(chmod(TestScratch.caseDir.path, 0o700), 0)
      XCTAssertEqual(mac.file.read(macId: macId).devices.count, 1, "前提: 保存できていない")
      take(mac)
      XCTAssertEqual(mac.file.read(macId: macId).devices.count, 0, label)
      mac.stop()
    }
  }

  func testARegistrationSavedWithoutADestinationIsKept() throws {
    let first = makeMac()
    let device = try first.register()
    try first.signIn(device).accepts("register_push", device.pushDestination())
    first.stop()
    var saved = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(contentsOf: savedFile)) as? [String: Any])
    var devices = try XCTUnwrap(saved["devices"] as? [[String: Any]])
    XCTAssertNotNil(devices[0].removeValue(forKey: "push"), "前提")
    saved["devices"] = devices
    try JSONSerialization.data(withJSONObject: saved).write(to: savedFile)

    let second = makeMac()
    XCTAssertEqual(second.access.devices.map(\.deviceKey), [device.publicKey])
    XCTAssertNil(second.access.devices.first?.push)
    try second.signIn(device).accepts("list_tabs")
  }

  func testRegistrationsCopiedToAnotherMacAreDiscarded() throws {
    let first = makeMac()
    _ = try first.register()
    first.stop()
    let second = makeMac(id: .success(UUID()))
    XCTAssertFalse(second.access.isEnabled)
    XCTAssertTrue(second.access.devices.isEmpty)
    XCTAssertFalse(FileManager.default.fileExists(atPath: savedFile.path))
  }

  func testAnUnreadableFileCountsAsNoRegistration() throws {
    try Data("{".utf8).write(to: savedFile)
    let mac = makeMac()
    XCTAssertFalse(mac.access.isEnabled)
    XCTAssertTrue(mac.access.devices.isEmpty)
    _ = try mac.register()
    XCTAssertEqual(mac.file.read(macId: macId).devices.count, 1)
  }

  func testWithoutAMacIdTheRegistrationsAreKeptAndNothingListens() throws {
    let first = makeMac()
    _ = try first.register()
    first.stop()
    let saved = try Data(contentsOf: savedFile)
    let second = makeMac(id: .failure(POSIXError(.EWOULDBLOCK)))
    second.access.setEnabled(true)
    second.access.offerRegistration()
    XCTAssertFalse(second.access.canRegister)
    guard case .failed = second.access.status else {
      return XCTFail("\(second.access.status)")
    }
    XCTAssertFalse(second.monitor.isWatching)
    XCTAssertEqual(try Data(contentsOf: savedFile), saved)
  }

  func testTheMacIdDependsOnTheHardwareAndTheStateDirectory() throws {
    let folder = TestScratch.caseDir.appendingPathComponent("state")
    let link = TestScratch.caseDir.appendingPathComponent("link")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder)
    let hardware = UUID()
    let id = MacIdentity.id(hardware: hardware, stateDir: folder)
    XCTAssertEqual(MacIdentity.id(hardware: hardware, stateDir: link), id)
    XCTAssertNotEqual(MacIdentity.id(hardware: hardware, stateDir: TestScratch.caseDir), id)
    XCTAssertNotEqual(MacIdentity.id(hardware: UUID(), stateDir: folder), id)
    XCTAssertNotEqual(id, hardware)
  }

  func testTheTailscaleRangeIsItsOwnPrefix() throws {
    for (text, isInside) in [
      ("fd7a:115c:a1e0::1", true), ("fd7a:115c:a1e0:ab12:4843:cd96:6258:b240", true),
      ("fd7a:115c:a1e1::1", false), ("fe80::1", false), ("::1", false),
    ] {
      let address = try XCTUnwrap(TailnetAddress(text))
      XCTAssertEqual(address.text, text)
      XCTAssertEqual(TailnetAddress.Range.tailscale.contains(address), isInside, text)
    }
    XCTAssertNil(TailnetAddress("100.64.0.1"))
  }
}
