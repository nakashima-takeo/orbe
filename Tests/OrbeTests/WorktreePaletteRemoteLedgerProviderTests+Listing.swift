import OrbeTestSupport
import XCTest

@testable import Orbe

extension WorktreePaletteRemoteLedgerProviderTests {

  func testUnreadableRemoteListLeavesEveryRowUnverified() throws {
    addRemote("origin", "me/r")
    try answer("me/r", found: "me/r")
    _ = try addWorktree("wt-feat", branch: "feat")
    let (_, provider) = makeProvider()
    provider.load()
    XCTAssertTrue(waitUntil(20) { provider.facts.remoteLedger != .pending }, "前提: 読めた一覧で台帳が確定する")

    provider.facts.remoteListing = .unreadable

    XCTAssertTrue(originUnverified(provider))
    XCTAssertEqual(provider.branchPRStates["feat"], .failed, "安全群に入らない側に倒れる")
  }
}
