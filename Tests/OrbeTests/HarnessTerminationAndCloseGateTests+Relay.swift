import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessTerminationAndCloseGateTests {
  func testQuitWaitsUntilTheCloudflareAuthorizationIsRevoked() throws {
    let wc = try restoreWorkspaces([
      WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])
    ])
    defer { wc.session.finalizeHarnessForTermination() }
    let cloudflare = CloudflareFake()
    cloudflare.faults[.accounts] = [.held]
    let installer = RelayInstaller(
      clientId: "client", program: try .forTest(), send: cloudflare.send,
      clock: ManualClock().makeTimers().clock)
    wc.relayInstaller = installer
    installer.start(.install, for: RelayStoreFake(), language: .ja)
    try RelaySettings.answerAuthorization()
    pumpMain(until: { cloudflare.held == 1 })
    let delegate = AppDelegate.failingOnConfirmation()
    var replies: [Bool] = []
    delegate.replyToShouldTerminate = { replies.append($0) }

    XCTAssertEqual(delegate.handleShouldTerminate(windowController: wc), .terminateLater)
    pumpMain(until: { !replies.isEmpty }, "終了が確定しない")
    XCTAssertEqual(cloudflare.sent(.revoke).count, 1)
  }
}
