import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension PushSenderTests {
  // 中継を削除すれば、外出先からでも、なくした iPhone への通知を止められる。
  func testNothingIsPushedWhileTheRelayIsMissing() throws {
    let relay = try StandInRelay()
    addTeardownBlock { @MainActor in relay.stop() }
    let access = push.mac.access
    try access.saveRelay(relay.installation)
    relay.refusal = .init(status: 503)
    try access.changeRoute(to: .relay)
    pumpMain(until: { access.status == .relay(.unreachable) }, "\(access.status)")
    setReportedState(tabs[1], "done", command: "codex")
    _ = push.sent(1)

    relay.refusal = .init(status: 404)
    push.mac.network.change()
    pumpMain(until: { access.status == .relay(.missing) }, "\(access.status)")
    setReportedState(tabs[2], "done", command: "codex")
    setReportedState(tabs[3], "waiting", command: "codex")
    setReportedState(tabs[3], "working", command: "codex")
    clock.advance(by: 10)
    relay.refusal = nil
    push.mac.network.change()
    pumpMain(until: { access.status == .relay(.waiting) }, "\(access.status)")
    let sent = push.sent(2)
    XCTAssertEqual(try tabId(of: sent.last), tabs[2].id, "終わった待ちを送った")
  }
}
