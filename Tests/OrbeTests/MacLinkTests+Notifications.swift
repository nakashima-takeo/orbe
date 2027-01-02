import Foundation
import OrbeRemoteWire
import OrbeTestSupport
import XCTest

@testable import OrbeRemoteClient

extension MacLinkTests {
  func testNotificationsTheLinkDoesNotKnowAreSkipped() throws {
    let mac = try makeStandIn()
    let phone = Phone()
    addTeardownBlock { @MainActor in phone.hangUp() }
    let link = phone.link(to: try mac.registered(macKey: PeerPublicKey(mac.key.publicKey)))
    link.resume()
    awaitStatus(.connected, of: link)
    for method in ["connection_closing", "later"] {
      mac.notify(#"{"jsonrpc":"2.0","method":"\#(method)","params":{"reason":"later"}}"#)
    }
    let id = UUID()
    let row = #"{"id":"\#(id)","name":"","rootPath":"/","order":0}"#
    mac.notify(
      #"{"jsonrpc":"2.0","method":"state_changed","params":{"workspaces":{"changed":[\#(row)],"#
        + #""removed":[]},"tabs":{"changed":[],"removed":[]}}}"#)
    pumpMain(until: { link.state?.workspaces.first?.id == id }, "次の通知が届かない")
    XCTAssertEqual(mac.connectionCount, 1)
  }
}
