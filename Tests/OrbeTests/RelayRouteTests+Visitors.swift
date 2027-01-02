import Foundation
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension RelayRouteTests {
  func testTheMacStopsWaitingOnlyWhileTooManyDevicesAreUnverified() throws {
    let relay = try makeRelay()
    let openings = LockedBox(0)
    let mac = RemoteMac(
      offersRelay: true,
      makeRelayChannel: {
        openings.mutate { $0 += 1 }
        return RelayChannel(to: $0, allowing: $1)
      })
    addTeardownBlock { @MainActor in mac.stop() }
    try mac.access.saveRelay(relay.installation)
    let secret = try mac.offer(by: .relay).secret
    let devices = (0..<16).map { _ in
      RelaySocket(to: relay.installation.url, as: .device(secret), queue: .main)
    }
    defer { for device in devices { device.close() } }
    for (index, device) in devices.enumerated() {
      awaitWaiting(mac)
      device.open { _ in }
      device.send(secret.registrationId) {}
      pumpMain(until: { mac.access.visitors.count == index + 1 }, "\(index + 1) 台目が届かない")
      mac.clock.advance(by: 0.25)
    }
    mac.clock.advance(by: 1)
    XCTAssertEqual(openings.get(), 16, "確かめていない相手が増え続ける")

    devices[0].close()
    awaitWaiting(mac)
    XCTAssertEqual(openings.get(), 17)
  }
}
