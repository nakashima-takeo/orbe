import OrbeTestSupport
import XCTest

@testable import Orbe

extension WorktreePaletteRemoteLedgerProviderTests {
  func testTheWorkBranchIsOpenedFromTheRemoteOfPushDefault() throws {
    addRemote("origin", "org/r")
    addRemote("fork", "me/r")
    XCTAssertTrue(git(["config", "remote.pushDefault", "fork"]).isSuccess)
    XCTAssertTrue(git(["update-ref", "refs/remotes/fork/issue/12", "HEAD"]).isSuccess)
    let subject = WorktreeBranchSubject.issue(
      try XCTUnwrap(GitHubItemID(repo: "org/r", number: 12)))
    let (_, provider) = makeProvider()

    provider.load()

    XCTAssertTrue(
      waitUntil(20) {
        provider.facts.hasLandedGit && provider.facts.remoteFetchLanded
          && provider.facts.branchPlanner.plan(for: subject) != .pending
      }, "前提: 用意の仕方が決まる")
    XCTAssertEqual(
      provider.facts.branchPlanner.plan(for: subject),
      .open(
        .remoteBranch(
          GitRemoteBranchRef(remote: "fork", branch: "issue/12"), existingWorktree: nil)))
  }
}
