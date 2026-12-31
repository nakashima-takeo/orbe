import Foundation
import OrbeRemoteClient
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension MacLinkTests {
  func testRegisteringKeepsTheSameConnectionInUse() throws {
    let (mac, phone) = makePair()
    let info = try mac.offer()
    let link = try phone.register(info, as: "書斎の iPhone").value()
    XCTAssertEqual(link.status, .connected)
    XCTAssertEqual(
      link.mac,
      RegisteredMac(
        id: info.macId, name: info.macName, host: info.host, port: info.port, macKey: info.macKey,
        lastConnectedAt: phone.date))
    XCTAssertEqual(link.clockOffset, Phone.clockOffset, accuracy: 0.001)
    XCTAssertEqual(mac.connectionCount, 1)
    XCTAssertEqual(mac.access.devices.map(\.name), ["書斎の iPhone"])

    link.resume()
    let reading = Attempt { () async throws(RequestFailure) in
      try await link.screenText(of: mac.target.tabId)
    }
    XCTAssertEqual(try reading.value(), TabTerminalFake.visibleText)
    XCTAssertEqual(mac.connectionCount, 1)
  }

  func testTheMacSaysWhyItDoesNotRegister() throws {
    let (mac, phone) = makePair()
    let used = try XCTUnwrap(mac.register().info)
    XCTAssertEqual(try phone.register(used).failure(), .used)

    let withdrawn = try mac.offer()
    mac.access.withdrawOffer()
    XCTAssertEqual(try phone.register(withdrawn).failure(), .expired)

    let info = try mac.offer()
    XCTAssertEqual(
      try phone.register(info, as: "").failure(), .refused(code: -32602, message: "invalid name"))

    let path = TestScratch.caseDir.path
    XCTAssertEqual(chmod(path, 0o500), 0)
    XCTAssertEqual(try phone.register(info).failure(), .notSaved)
    XCTAssertEqual(chmod(path, 0o700), 0)
    XCTAssertEqual(try phone.register(info).value().status, .connected)
  }

  func testAMacThatCannotBeReachedMayHaveLetTheInfoExpire() throws {
    let (mac, phone) = makePair()
    let info = try mac.offer()
    phone.tailnet.turn(isUp: false)
    XCTAssertEqual(try phone.register(info).failure(), .noTailnet)
    phone.tailnet.turn(isUp: true)

    mac.goAway()
    XCTAssertEqual(try phone.register(info).failure(), .noResponse)
    phone.date = info.expiresAt.date
    XCTAssertEqual(try phone.register(info).failure(), .expired)

    mac.comeBack()
    XCTAssertEqual(try phone.register(info).value().status, .connected)
  }
}
