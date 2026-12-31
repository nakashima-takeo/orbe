import CryptoKit
import Foundation
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension RemoteConnectionTests {
  func testARegistrationInfoRegistersOneDevice() throws {
    let mac = makeMac()
    let device = try mac.register()
    XCTAssertNil(mac.access.offer, "登録が済んだら忘れる")
    var other = RemoteDevice(name: "iPad")
    other.info = device.info
    let wire = try mac.dial()
    try wire.refuses("register", other.registration(), with: -32013)
    try wire.accepts("register", device.registration())
    mac.clock.advance(by: RegistrationOffer.lifetime)
    try mac.dial().accepts("register", device.registration())
    XCTAssertEqual(mac.access.devices.map(\.deviceKey), [device.publicKey])
  }

  func testARegistrationInfoThatWasWithdrawnOrTimedOutIsExpired() throws {
    let mac = makeMac()
    let registered = try mac.register()
    var device = RemoteDevice(name: "iPad")

    device.info = try mac.offer()
    mac.clock.advance(by: RegistrationOffer.lifetime)
    XCTAssertNil(mac.access.offer)
    try mac.dial().refuses("register", device.registration(), with: -32012, "期限が切れた")

    device.info = try mac.offer()
    mac.access.withdrawOffer()
    try mac.dial().refuses("register", device.registration(), with: -32012, "取り消した")

    device.info = try mac.offer()
    _ = try mac.offer()
    try mac.dial().refuses("register", device.registration(), with: -32012, "新しいものを出した")

    var again = registered
    again.info = device.info
    try mac.dial().refuses(
      "register", again.registration(), with: -32012,
      "登録済みのデバイスでも、済んでいない登録の情報を「登録した」とは答えない")
    XCTAssertEqual(mac.access.devices.count, 1)
  }

  func testAWrongSecretDoesNotRegisterOrSpendTheInfo() throws {
    let mac = makeMac()
    var device = RemoteDevice()
    let info = try mac.offer()
    device.info = info
    device.info?.secret = .remoteNonce()
    try mac.dial().refuses("register", device.registration(), with: -32012)
    XCTAssertTrue(mac.access.devices.isEmpty)
    device.info = info
    try mac.dial().accepts("register", device.registration())
  }

  func testRegisteringAgainRenewsTheSameDevice() throws {
    let mac = makeMac()
    var device = try mac.register()
    _ = try mac.signIn(device)
    let first = try XCTUnwrap(mac.access.devices.first)
    device.name = "書斎の iPhone"
    let renewed = try mac.register(device)
    let second = try XCTUnwrap(mac.access.devices.first)
    XCTAssertEqual(mac.access.devices.count, 1)
    XCTAssertEqual(second.name, "書斎の iPhone")
    XCTAssertNotEqual(second.macKey.publicKey, first.macKey.publicKey)
    XCTAssertEqual(second.lastConnectedAt, first.lastConnectedAt)
    _ = try mac.signIn(renewed)
  }

  func testUnreadableValuesAreRefusedWithoutSpendingTheInfo() throws {
    let mac = makeMac()
    var device = RemoteDevice()
    device.info = try mac.offer()
    let wire = try mac.dial()
    for name in ["", " \n", "\u{1}\u{202E}", String(repeating: "あ", count: 65)] {
      device.name = name
      try wire.refuses("register", device.registration(), with: -32602, name)
    }
    device.name = "iPhone"
    var request = try device.registration()
    request.deviceKey = Data(count: 33)
    try wire.refuses("register", request, with: -32602, "公開鍵として読めない")
    try wire.refuses("register", ["name": "iPhone"], with: -32602, "足りない")

    device.name = "i\u{1}" + String(repeating: "あ", count: 63)
    try wire.accepts("register", device.registration())
    XCTAssertEqual(mac.access.devices.map(\.name), ["i" + String(repeating: "あ", count: 63)])
  }

  func testAnInfoThatCouldNotBeSavedCanBeSentAgain() throws {
    let mac = makeMac()
    var device = RemoteDevice()
    device.info = try mac.offer()
    let path = TestScratch.caseDir.path
    XCTAssertEqual(chmod(path, 0o500), 0)
    try mac.dial().refuses("register", device.registration(), with: -32000)
    XCTAssertTrue(mac.access.devices.isEmpty)
    XCTAssertEqual(chmod(path, 0o700), 0)
    try mac.dial().accepts("register", device.registration())
    XCTAssertEqual(mac.access.devices.count, 1)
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
    try macs[0].access.remove(onFirst.publicKey)
    try macs[1].signIn(onSecond).accepts("list_tabs")
  }
}
