import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension RelayRouteTests {
  // npm start --prefix relay が出す URL を、ORBE_RELAY_URL に渡す。
  func testTheRelayProgramJoinsTheMacAndTheDevice() throws {
    guard let text = ProcessInfo.processInfo.environment["ORBE_RELAY_URL"] else {
      throw XCTSkip("中継を起動していない")
    }
    let relay = RelayInstallation(
      url: try XCTUnwrap(URL(string: text)), token: Data(repeating: 7, count: 32),
      account: .init(id: "account", name: "個人"), programHash: Data())
    try checkRegistration(by: .relay, through: relay)
  }
}
