import OrbeTerminalHost
import XCTest

final class HostLifetimeTests: OrbeTestCase {
  func testAQuitRequestIsNeitherFollowedNorRememberedWhileAScreenIsConnected() {
    let lifetime = HostLifetime(onStop: {}, onEnd: {})
    XCTAssertTrue(lifetime.admitConnection())
    XCTAssertTrue(lifetime.admitTerminal())

    lifetime.quitRequested()
    XCTAssertTrue(lifetime.admitTerminal(), "画面側がつながっている間の要求で、終わり始めた")
    lifetime.connectionClosed()
    XCTAssertTrue(lifetime.admitTerminal(), "画面側がつながっている間の要求で、切れた後に終わり始めた")

    lifetime.quitRequested()
    XCTAssertFalse(lifetime.admitTerminal(), "画面側がつながっていないのに、要求に従わない")
  }
}
