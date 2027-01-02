import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

// 中継を削除すれば、外出先からでも、なくした iPhone への通知を止められる。
extension PushSenderTests {
  private var access: RemoteAccess { push.mac.access }

  private func makeRelay() throws -> StandInRelay {
    let relay = try StandInRelay()
    addTeardownBlock { @MainActor in relay.stop() }
    try access.saveRelay(relay.installation)
    relay.refusal = .init(status: 503)
    try access.changeRoute(to: .relay)
    awaitRelay(.unreachable)
    return relay
  }

  private func awaitRelay(
    _ status: RelayConnector.Status, file: StaticString = #filePath, line: UInt = #line
  ) {
    pumpMain(
      until: { access.status == .relay(status) }, "\(access.status)", file: file, line: line)
  }

  // 通知を止めていなければ、この間に送る。止めている間に終わった待ちは、後からも送らない。
  private func waitAndResume(file: StaticString = #filePath, line: UInt = #line) {
    setReportedState(tabs[3], "waiting", command: "codex")
    pumpMain(
      until: { session.pushNotices.contains { $0.source == .tab(tabs[3].id) } },
      "待ちが一覧に載らない", file: file, line: line)
    for _ in 0..<3 { nextTurn(file: file, line: line) }
    setReportedState(tabs[3], "working", command: "codex")
  }

  func testNothingIsPushedFromWhenTheRelayIsMissingUntilItAnswersAgain() throws {
    let relay = try makeRelay()
    setReportedState(tabs[1], "done", command: "codex")
    XCTAssertEqual(try tabId(of: push.sent(1).last), tabs[1].id, "中継に届かないだけで止めた")

    relay.refusal = .init(status: 404)
    push.mac.network.change()
    awaitRelay(.missing)
    waitAndResume()

    relay.refusal = .init(status: 503)
    push.mac.network.change()
    awaitRelay(.unreachable)
    waitAndResume()

    access.willSleep()
    waitAndResume()
    access.didWake()
    waitAndResume()
    awaitRelay(.unreachable)
    waitAndResume()

    push.reopen()
    push.start()
    waitAndResume()
    awaitRelay(.unreachable)
    waitAndResume()

    setReportedState(tabs[2], "done", command: "codex")
    relay.refusal = nil
    push.mac.network.change()
    awaitRelay(.waiting)
    XCTAssertEqual(try tabId(of: push.sent(2).last), tabs[2].id, "止めている間の待ちを送った")
  }

  func testPushesResumeWithARefusalOrWithoutTheRelay() throws {
    let relay = try makeRelay()
    relay.refusal = .init(status: 404)
    push.mac.network.change()
    awaitRelay(.missing)
    setReportedState(tabs[1], "done", command: "codex")
    relay.refusal = .init(status: 403, reason: "refused")
    push.mac.network.change()
    awaitRelay(.refused)
    XCTAssertEqual(try tabId(of: push.sent(1).last), tabs[1].id, "中継があるのに止めた")

    relay.refusal = .init(status: 404)
    push.mac.network.change()
    awaitRelay(.missing)
    setReportedState(tabs[2], "done", command: "codex")
    try access.changeRoute(to: .tailscale)
    XCTAssertEqual(try tabId(of: push.sent(2).last), tabs[2].id, "中継を使わないのに止めた")
  }
}
