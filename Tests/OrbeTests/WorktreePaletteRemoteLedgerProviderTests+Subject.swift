import OrbeTestSupport
import XCTest

@testable import Orbe

/// git の設定 `remote.pushDefault` が、Issue のブランチを探す remote の順序に反映されること。
///
/// 壊れると何が起きるか: 自分の fork へ push する設定のクローンで、fork に push 済みの `issue/<N>` を開けず、同名の
/// 別のブランチを作ろうとして失敗する。
extension WorktreePaletteRemoteLedgerProviderTests {
  /// `remote.pushDefault` が origin 以外を指すなら、その remote が push 先で、Issue のブランチをそこから開く。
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
      .open(.remoteBranch(name: "fork/issue/12", existingWorktree: nil)))
  }
}
