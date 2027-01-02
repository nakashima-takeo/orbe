import Foundation
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeRemoteClient

@MainActor
final class RelayRouteTests: OrbeTestCase {
  func makeMac(offersRelay: Bool = true) -> RemoteMac {
    let mac = RemoteMac(offersRelay: offersRelay)
    addTeardownBlock { @MainActor in mac.stop() }
    return mac
  }

  func makePhone() -> Phone {
    let phone = Phone()
    addTeardownBlock { @MainActor in phone.hangUp() }
    return phone
  }

  func makeRelay() throws -> StandInRelay {
    let relay = try StandInRelay()
    addTeardownBlock { @MainActor in relay.stop() }
    return relay
  }

  // 待機の接続は 1 秒に 5 本までなので、段の間で Mac の時計を進める。
  func register(
    _ phone: Phone, on mac: RemoteMac, by route: RemoteRoute, file: StaticString = #filePath,
    line: UInt = #line
  ) throws -> MacLink {
    mac.clock.advance(by: 1)
    let registering = phone.register(try mac.offer(by: route, file: file, line: line))
    let code = try registering.awaitCode(file: file, line: line)
    pumpMain(until: { mac.pending?.candidate != nil }, "番号が届かない", file: file, line: line)
    registering.registration.accept(code)
    mac.clock.advance(by: 1)
    try mac.approve(file: file, line: line)
    let link = try registering.attempt.value(file: file, line: line)
    awaitStatus(.connected, of: link, file: file, line: line)
    return link
  }

  func awaitStatus(
    _ status: MacLink.Status, of link: MacLink, file: StaticString = #filePath, line: UInt = #line
  ) {
    pumpMain(until: { link.status == status }, "\(link.status)", file: file, line: line)
  }

  func awaitWaiting(
    _ mac: RemoteMac, file: StaticString = #filePath, line: UInt = #line
  ) {
    pumpMain(
      until: { mac.access.entrance?.isReady == true }, "\(mac.access.status)", file: file,
      line: line)
  }

  func testARegistrationWorksTheSameOnEitherRoute() throws {
    let relay = try makeRelay()
    for route in [RemoteRoute.tailscale, .relay] {
      try checkRegistration(by: route, through: relay.installation)
    }
  }

  func checkRegistration(
    by route: RemoteRoute, through relay: RelayInstallation
  ) throws {
    let (mac, phone) = (makeMac(), makePhone())
    phone.tailnet.turn(isUp: route == .tailscale)
    try mac.access.saveRelay(relay)
    let link = try register(phone, on: mac, by: route)
    XCTAssertEqual(mac.access.contents?.route, route)
    XCTAssertEqual(
      link.mac.endpoint, route == .relay ? .relay(relay.url) : mac.access.endpoint)

    let workspace = RemoteState.Workspace(id: UUID(), name: "a", rootPath: "/tmp", order: 0)
    let state = RemoteState(workspaces: [workspace], tabs: [], requests: [])
    mac.publish(state)
    pumpMain(until: { link.state == state }, "変化が届かない")
    let reading = Attempt { () async throws(RequestFailure) in
      try await link.screenText(of: mac.target.tabId)
    }
    XCTAssertEqual(try reading.value(), TabTerminalFake.visibleText)

    mac.clock.advance(by: 1)
    mac.access.remove(phone.publicKey)
    phone.awaitWaits([1, 15])
    XCTAssertNil(mac.access.entrance, "登録が無くなっても、つながったまま")
    phone.clock.advance(by: 15)
    awaitStatus(.unreachable(route == .relay ? .macAbsent : .macUnreachable), of: link)
  }

  func testOnlyTheChosenRouteIsOpenAndOnlyWhileItIsNeeded() throws {
    let relay = try makeRelay()
    let mac = makeMac()
    try mac.access.saveRelay(relay.installation)
    mac.access.setEnabled(true)
    XCTAssertEqual(mac.access.status, .noDevice)
    XCTAssertEqual(relay.requests, [])

    let info = try mac.offer(by: .relay)
    XCTAssertEqual(info.endpoint, relay.endpoint)
    XCTAssertEqual(mac.access.status, .relay(.waiting))
    XCTAssertFalse(mac.monitor.isWatching, "中継を選んだのに、Tailscale で待ち受ける")
    mac.clock.advance(by: RegistrationOffer.lifetime)
    XCTAssertEqual(mac.access.status, .noDevice)
    pumpMain(until: { relay.connectionCount == 0 }, "登録が無いまま期限が切れたのに、中継につながったまま")
  }

  func testNoRouteStaysOpenAfterItIsTurnedOffOrReplaced() throws {
    let relay = try makeRelay()
    let mac = makeMac()
    try mac.access.saveRelay(relay.installation)
    _ = try register(makePhone(), on: mac, by: .relay)
    pumpMain(until: { relay.connectionCount == 3 }, "次の待機の接続を開かない")
    mac.access.setEnabled(false)
    XCTAssertEqual(mac.access.status, .off)
    pumpMain(until: { relay.connectionCount == 0 }, "オフにしても、中継につながったまま")

    let count = relay.requests.count
    try mac.access.changeRoute(to: .tailscale)
    mac.access.setEnabled(true)
    XCTAssertNotNil(mac.port)
    let other = makePhone().register(try mac.offer())
    _ = try other.awaitCode()
    XCTAssertEqual(relay.requests.count, count, "Tailscale を選んだのに、中継につなぐ")
  }

  func testTheRouteIsAskedUntilADeviceIsRegistered() throws {
    let id = UUID()
    let mac = RemoteMac(id: .success(id), offersRelay: true)
    addTeardownBlock { @MainActor in mac.stop() }
    XCTAssertEqual(mac.access.routeChoice, .ask)
    mac.monitor.change(to: nil)
    XCTAssertEqual(mac.access.routeChoice, .ask, "Tailscale の有無で、進む画面が変わる")
    XCTAssertEqual(makeMac(offersRelay: false).access.routeChoice, .use(.tailscale))

    let relay = try makeRelay()
    try mac.access.saveRelay(relay.installation)
    _ = try mac.offer(by: .relay)
    XCTAssertNil(mac.access.contents?.route, "設置と QR コードの表示だけで、接続方法が決まった")
    XCTAssertEqual(mac.access.route, .relay)
    mac.access.closeRegistration()
    XCTAssertNil(mac.access.route)

    mac.monitor.change(to: RemoteMac.loopback)
    let phone = makePhone()
    _ = try register(phone, on: mac, by: .tailscale)
    XCTAssertEqual(mac.access.routeChoice, .use(.tailscale))
    mac.access.remove(phone.publicKey)
    XCTAssertEqual(mac.access.routeChoice, .use(.tailscale), "登録をすべて解除すると、聞き直す")
    XCTAssertEqual(try mac.offer(by: .relay).endpoint, mac.access.endpoint)
    let reopened = RemoteMac(id: .success(id), offersRelay: true)
    addTeardownBlock { @MainActor in reopened.stop() }
    XCTAssertEqual(reopened.access.contents?.route, .tailscale, "保存していない")
  }

  func testAFileWithoutTheRouteIsReadAsTailscaleOnlyWithDevices() throws {
    for hasDevice in [false, true] {
      let id = UUID()
      let mac = RemoteMac(id: .success(id), offersRelay: true)
      if hasDevice { _ = try mac.register() } else { mac.access.setEnabled(true) }
      mac.stop()
      let file = TestScratch.caseDir.appendingPathComponent(RemoteAccessFile.name)
      var fields = try XCTUnwrap(
        JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
      fields["route"] = nil
      try JSONSerialization.data(withJSONObject: fields).write(to: file)

      let other = RemoteMac(id: .success(id), offersRelay: true)
      addTeardownBlock { @MainActor in other.stop() }
      XCTAssertEqual(other.access.contents?.route, hasDevice ? .tailscale : nil)
      XCTAssertEqual(other.access.devices.count, hasDevice ? 1 : 0)
      try FileManager.default.removeItem(at: file)
    }
  }

  func testTheInfoWaitsForTheRelayToBeSavedAndThenForTheConnection() throws {
    let mac = makeMac()
    mac.access.offerRegistration(by: .relay)
    XCTAssertNil(mac.access.entrance)
    XCTAssertNil(try preparation(of: mac).waitingSince, "設置を待つ間を、接続を待つ時間に数えた")

    let relay = try makeRelay()
    relay.isSilent = true
    mac.clock.advance(by: 60)
    try mac.access.saveRelay(relay.installation)
    XCTAssertEqual(try preparation(of: mac).waitingSince, mac.access.clock.now())
    XCTAssertEqual(mac.access.status, .relay(.connecting))
    XCTAssertNil(mac.access.registrationInfo)
    mac.clock.advance(by: 9)
    XCTAssertEqual(mac.access.status, .relay(.connecting))
    mac.clock.advance(by: 1)
    XCTAssertEqual(mac.access.status, .relay(.unreachable))

    mac.clock.advance(by: RegistrationOffer.lifetime)
    relay.isSilent = false
    mac.network.change()
    pumpMain(until: { mac.access.registrationInfo != nil }, "QR コードが出ない")
    let offer = try XCTUnwrap(mac.access.offer)
    XCTAssertEqual(
      offer.deadline, mac.access.clock.now() + RegistrationOffer.lifetime,
      "つながる前から期限を数えた")
  }

  private func preparation(of mac: RemoteMac) throws -> RegistrationPreparation {
    let preparation: RegistrationPreparation? =
      if case .preparing(let preparation) = mac.access.registration { preparation } else { nil }
    return try XCTUnwrap(preparation, "登録の情報を出す前の段ではない")
  }
}
