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
    let registered = try phone.connect(to: mac)
    registered.suspend()
    let link = phone.link(to: registered.mac)
    let first = destination("a1b2")
    link.pushDestination = first
    link.resume()
    awaitDestination(first, on: mac)
    let second = destination("c3d4")
    link.pushDestination = second
    awaitDestination(second, on: mac)

    mac.access.updatePush(of: phone.publicKey) { $0.destination = nil }
    mac.goAway()
    awaitStatus(.connecting, of: link)
    mac.comeBack()
    phone.awaitWaits([1, 15])
    phone.clock.advance(by: 1)
    awaitDestination(second, on: mac)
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

  func testNothingButTheGreetingIsSentBeforeItsReply() throws {
    let phone = makePair().1
    let mac = try makeStandIn()
    mac.answers["hello"] = .silence
    let link = phone.link(to: try mac.registered(macKey: PeerPublicKey(mac.key.publicKey)))
    link.pushDestination = destination("a1b2")
    link.resume()
    let reading = Attempt { () async throws(RequestFailure) in try await link.screenText(of: 1) }
    phone.awaitWaits([5, 10, 15, 15])
    phone.clock.advance(by: 5)
    phone.awaitWaits([5, 5, 10, 10])
    XCTAssertEqual(mac.requests, ["hello"])

    mac.answers["hello"] = nil
    phone.clock.advance(by: 5)
    phone.awaitWaits([1, 5, 5])
    phone.clock.advance(by: 1)
    XCTAssertEqual(try reading.failure(), .unreadableReply)
    pumpMain(until: { mac.requests.count == 5 }, "\(mac.requests)")
    XCTAssertEqual(mac.requests.prefix(3), ["hello", "hello", "watch_state"])
    XCTAssertEqual(Set(mac.requests.suffix(2)), ["get_tab_text", "register_push"])
  }
}
