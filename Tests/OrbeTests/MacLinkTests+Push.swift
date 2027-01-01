import CryptoKit
import Foundation
import OrbeRemoteClient
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import Orbe

extension MacLinkTests {
  private func destination(_ token: String) -> PushDestination {
    PushDestination(
      token: token, environment: .development,
      encryptionKey: P256.KeyAgreement.PrivateKey().publicKey.compressedRepresentation)
  }

  private func awaitDestination(
    _ destination: PushDestination, on mac: RemoteMac, file: StaticString = #filePath,
    line: UInt = #line
  ) {
    pumpMain(
      until: { mac.access.devices.first?.push?.destination == destination }, "宛先が届かない",
      file: file, line: line)
  }

  func testThePushDestinationReachesTheMacOnEveryConnectionAndChange() throws {
    let (mac, phone) = makePair()
    let link = try phone.connect(to: mac)
    let first = destination("a1b2")
    link.pushDestination = first
    awaitDestination(first, on: mac)
    let second = destination("c3d4")
    link.pushDestination = second
    awaitDestination(second, on: mac)

    mac.access.updatePush(of: phone.deviceKey.publicKey) { $0.destination = nil }
    mac.goAway()
    awaitStatus(.connecting, of: link)
    mac.comeBack()
    phone.awaitWaits([1, 15])
    phone.clock.advance(by: 1)
    awaitDestination(second, on: mac)
  }

  func testADestinationGivenBeforeConnectingIsSentOnceConnected() throws {
    let (mac, phone) = makePair()
    let registered = try phone.connect(to: mac)
    registered.suspend()
    let link = phone.link(to: registered.mac)
    let destination = destination("a1b2")
    link.pushDestination = destination
    link.resume()
    awaitDestination(destination, on: mac)
  }

  func testARefusedDestinationDoesNotDisturbTheLink() throws {
    let (mac, phone) = makePair()
    let link = try phone.connect(to: mac)
    link.pushDestination = destination("16 進ではない")
    let reading = Attempt { () async throws(RequestFailure) in
      try await link.screenText(of: mac.target.tabId)
    }
    XCTAssertEqual(try reading.value(), TabTerminalFake.visibleText)
    XCTAssertEqual(link.status, .connected)
    XCTAssertNil(mac.access.devices.first?.push)
  }
}
