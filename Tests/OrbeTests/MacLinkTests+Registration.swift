import Foundation
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeRemoteClient

extension MacLinkTests {
  func testRegisteringKeepsTheSameConnectionInUse() throws {
    let (mac, phone) = makePair()
    let info = try mac.offer()
    let registering = phone.register(info, as: "書斎の iPhone")
    try phone.approve(registering, on: mac)
    let connections = { mac.server.queue.sync { mac.server.connections } }
    let registered = try XCTUnwrap(connections().first)
    let link = try registering.attempt.value()
    awaitStatus(.connected, of: link)
    let device = try XCTUnwrap(mac.access.devices.first)
    var expected = RegisteredMac(info, linkSecret: device.linkSecret)
    expected.lastConnectedAt = phone.date
    XCTAssertEqual(link.mac, expected)
    XCTAssertEqual(link.clockOffset, Phone.clockOffset, accuracy: 0.001)
    XCTAssertEqual(device.name, "書斎の iPhone")

    link.resume()
    let reading = Attempt { () async throws(RequestFailure) in
      try await link.screenText(of: mac.target.tabId)
    }
    XCTAssertEqual(try reading.value(), TabTerminalFake.visibleText)
    XCTAssertEqual(connections().map { $0 === registered }, [true], "つなぎ直した")
  }

  func testTheTimeTakenToAcceptTheNumberDoesNotShiftTheClock() throws {
    let (mac, phone) = makePair()
    let registering = phone.register(try mac.offer())
    let code = try registering.awaitCode()
    pumpMain(until: { mac.pending?.candidate != nil }, "番号が届かない")
    try mac.approve()
    pumpMain(until: { registering.registration.isApproved }, "応答が届かない")
    phone.date += 60
    registering.registration.accept(code)
    let link = try registering.attempt.value()
    awaitStatus(.connected, of: link)
    XCTAssertEqual(link.clockOffset, Phone.clockOffset, accuracy: 0.001)
  }

  func testTheMacSaysWhyItDoesNotRegister() throws {
    let (mac, phone) = makePair()
    let info = try mac.offer()
    XCTAssertEqual(
      try phone.register(info, as: "").attempt.failure(),
      .refused(code: -32602, message: "invalid name"))
    let other = try mac.propose(with: info)
    XCTAssertEqual(try phone.register(info).attempt.failure(), .used)
    other.wire.teardown()

    let ends: [(RegistrationFailure, () throws -> Void)] = [
      (.expired, { mac.access.closeRegistration() }),
      (.declined, { mac.access.decline(try XCTUnwrap(mac.pending?.candidate)) }),
      (
        .notSaved,
        {
          XCTAssertEqual(chmod(TestScratch.caseDir.path, 0o500), 0)
          try mac.approve()
          XCTAssertEqual(chmod(TestScratch.caseDir.path, 0o700), 0)
        }
      ),
    ]
    for (failure, end) in ends {
      let registering = phone.register(try mac.offer())
      registering.registration.accept(try registering.awaitCode())
      pumpMain(until: { mac.pending?.candidate != nil }, "番号が届かない")
      try end()
      XCTAssertEqual(try registering.attempt.failure(), failure)
      XCTAssertNil(registering.registration.code)
    }
    XCTAssertEqual(mac.access.devices.count, 0)
  }

  func testAMacThatCannotBeReachedMayHaveLetTheInfoExpire() throws {
    let (mac, phone) = makePair()
    let info = try mac.offer()
    phone.tailnet.turn(isUp: false)
    XCTAssertEqual(try phone.register(info).attempt.failure(), .unreachable(.noTailnet))
    phone.tailnet.turn(isUp: true)

    let waiting = phone.register(info)
    _ = try waiting.awaitCode()
    mac.goAway()
    phone.awaitWaits([1])
    XCTAssertEqual(try phone.register(info).attempt.failure(), .unreachable(.macUnreachable))
    phone.date = info.expiresAt.date
    XCTAssertEqual(try phone.register(info).attempt.failure(), .expired)
    phone.clock.advance(by: 1)
    XCTAssertEqual(try waiting.attempt.failure(), .expired, "期限が切れても、番号を出したまま待つ")

    mac.comeBack()
    let registering = phone.register(info)
    try phone.approve(registering, on: mac)
    awaitStatus(.connected, of: try registering.attempt.value())
  }
}
