import Foundation
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeRemoteClient

extension RelayRouteTests {
  private func awaitInfo(
    _ mac: RemoteMac, file: StaticString = #filePath, line: UInt = #line
  ) throws -> RegistrationInfo {
    pumpMain(
      until: { mac.access.registrationInfo != nil }, "登録の情報が出ない", file: file, line: line)
    return try XCTUnwrap(mac.access.registrationInfo, file: file, line: line)
  }

  func testEveryRegisteredDeviceMovesToTheNewRouteByReadingOneInfo() throws {
    let relay = try makeRelay()
    let mac = makeMac()
    try mac.access.saveRelay(relay.installation)
    let phones = [makePhone(), makePhone()]
    let links = try phones.map { try register($0, on: mac, by: .tailscale) }
    let secrets = mac.access.devices.map(\.linkSecret)

    try mac.access.changeRoute(to: .relay)
    XCTAssertNil(mac.port, "前の経路が開いたまま")
    let info = try awaitInfo(mac)
    XCTAssertEqual(info.endpoint, relay.endpoint)
    for (phone, link) in zip(phones, links) {
      phone.tailnet.turn(isUp: false)
      mac.clock.advance(by: 1)
      awaitWaiting(mac)
      let registering = phone.register(info, known: link.mac)
      let moved = try registering.attempt.value()
      XCTAssertNil(registering.registration.code, "番号の確認を求めた")
      link.close()
      awaitStatus(.connected, of: moved)
      XCTAssertEqual(moved.mac.endpoint, relay.endpoint)
      XCTAssertEqual(moved.mac.linkSecret, link.mac.linkSecret)
    }
    XCTAssertEqual(mac.access.devices.map(\.linkSecret), secrets)
    XCTAssertEqual(mac.connectionCount, 2)
  }

  func testADeviceThatHasNotReadTheInfoReturnsWhenTheRouteIsPutBack() throws {
    let relay = try makeRelay()
    let (mac, phone) = (makeMac(), makePhone())
    try mac.access.saveRelay(relay.installation)
    let link = try register(phone, on: mac, by: .tailscale)
    let port = mac.port
    try mac.access.changeRoute(to: .relay)
    phone.awaitWaits([1, 15])
    try mac.access.changeRoute(to: .tailscale)
    XCTAssertEqual(mac.port, port)
    phone.clock.advance(by: 1)
    awaitStatus(.connected, of: link)
  }

  func testNothingChangesWhenTheNewRouteCannotBeReached() throws {
    let relay = try makeRelay()
    let (mac, phone) = (makeMac(), makePhone())
    try mac.access.saveRelay(relay.installation)
    let link = try register(phone, on: mac, by: .tailscale)
    let reveals = phone.reveals
    try mac.access.changeRoute(to: .relay)
    let info = try awaitInfo(mac)
    let reasons: [(StandInRelay.Refusal, UnreachableReason)] = [
      (.init(status: 503, reason: "absent"), .macAbsent), (.init(status: 404), .relayUnreachable),
      (.init(status: 429), .relayLimit), (.init(status: 503), .relayUnreachable),
    ]
    for (refusal, reason) in reasons {
      relay.refusal = refusal
      let count = relay.count(of: "/1/device")
      XCTAssertEqual(
        try phone.register(info, known: link.mac).attempt.failure(), .unreachable(reason))
      XCTAssertEqual(relay.count(of: "/1/device"), count + 1, "\(reason)")
    }
    XCTAssertEqual(phone.reveals, reveals, "ふつうの登録へ進んだ")
  }

  func testADeviceRemovedOnTheMacIsRegisteredByTheSameInfo() throws {
    let relay = try makeRelay()
    for route in [RemoteRoute.tailscale, .relay] {
      let (mac, phone) = (makeMac(), makePhone())
      try mac.access.saveRelay(relay.installation)
      _ = try register(makePhone(), on: mac, by: route)
      let link = try register(phone, on: mac, by: route)
      link.close()
      mac.access.remove(phone.publicKey)
      mac.clock.advance(by: 1)
      let registering = phone.register(try mac.offer(), known: link.mac)
      mac.clock.advance(by: 1)
      try phone.approve(registering, on: mac)
      let renewed = try registering.attempt.value()
      awaitStatus(.connected, of: renewed)
      XCTAssertNotEqual(renewed.mac.linkSecret, link.mac.linkSecret)
    }
  }

  func testTheRouteStaysWhenTheChangeCannotBeSaved() throws {
    let relay = try makeRelay()
    let (mac, phone) = (makeMac(), makePhone())
    try mac.access.saveRelay(relay.installation)
    let link = try register(phone, on: mac, by: .tailscale)
    XCTAssertEqual(chmod(TestScratch.caseDir.path, 0o500), 0)
    XCTAssertThrowsError(try mac.access.changeRoute(to: .relay))
    let other = RelayInstallation(
      url: relay.installation.url, token: .remoteNonce(), account: relay.installation.account,
      programHash: Data())
    XCTAssertThrowsError(try mac.access.saveRelay(other))
    XCTAssertEqual(chmod(TestScratch.caseDir.path, 0o700), 0)
    XCTAssertEqual(mac.access.route, .tailscale)
    XCTAssertEqual(mac.access.relay, relay.installation)
    XCTAssertNil(mac.access.registrationInfo)
    XCTAssertEqual(link.status, .connected)
    XCTAssertEqual(relay.requests, [])
  }

  func testLosingTheRelayRemovesTheDevicesThatUseIt() throws {
    let (relay, other) = (try makeRelay(), try makeRelay())
    for replacement in [nil, other.installation] {
      for route in [RemoteRoute.tailscale, .relay] {
        let (mac, phone) = (makeMac(), makePhone())
        try mac.access.saveRelay(relay.installation)
        let link = try register(phone, on: mac, by: route)
        if let replacement {
          try mac.access.replaceRelay(with: replacement)
        } else {
          mac.access.removeRelay()
        }
        XCTAssertEqual(mac.access.relay, replacement)
        XCTAssertEqual(mac.access.devices.isEmpty, route == .relay)
        XCTAssertEqual(mac.access.entrance == nil, route == .relay)
        if route == .relay { pumpMain(until: { mac.connectionCount == 0 }, "接続が残る") }
        link.close()
      }
    }
  }
}
