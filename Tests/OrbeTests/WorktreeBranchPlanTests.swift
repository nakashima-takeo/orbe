import XCTest

@testable import Orbe

/// ブランチの行き先から用意の仕方を決める規則（`WorktreeRepoFacts.plan(for:…)`）。PR のブランチは、手元に無くても
/// origin 以外の remote にあれば、その remote のブランチを開く（作成の直前に fetch する）。
///
/// 壊れると何が起きるか: origin が自分の fork で本体を upstream に登録したクローンで、まだ fetch していない upstream の
/// PR が「開けない」になる。逆に origin の PR で手元に無いブランチを開こうとして、作成が「ブランチが無い」で落ちる。
final class WorktreeBranchPlanTests: OrbeTestCase {
  private func plan(
    _ target: WorktreeBranchTarget, local: [String] = [], remote: [String] = []
  ) -> WorktreeBranchPlan {
    WorktreeRepoFacts.plan(
      for: target, worktrees: [],
      localBranches: local.map { GitBranch(name: $0, relativeDate: "now", upstream: nil) },
      remoteBranches: remote.map { GitBranch(name: $0, relativeDate: "now", upstream: nil) },
      newBranchRules: WorktreeNewBranchRules(
        localBranches: local, remoteBranches: remote, remoteBranchesLanded: true,
        worktreePaths: [], template: "~/wt/{slug}", repoPath: NSHomeDirectory() + "/src/r"))
  }

  func testAPullRequestBranchOnlyOnAnotherRemoteOpensThatRemotesBranch() {
    XCTAssertEqual(
      plan(.branch(name: "feat", pullRequest: 9, remotes: ["origin", "upstream"])),
      .open(.remoteBranch(name: "upstream/feat", existingWorktree: nil)))
  }

  /// 手元にある ref を先に使う（origin が先頭）。
  func testAPullRequestBranchAlreadyFetchedOpensTheLocalRef() {
    XCTAssertEqual(
      plan(
        .branch(name: "feat", pullRequest: 9, remotes: ["origin", "upstream"]),
        remote: ["origin/feat", "upstream/feat"]),
      .open(.remoteBranch(name: "origin/feat", existingWorktree: nil)))
  }

  /// origin はパレットを開いたときに裏で fetch するので、それが着地した後に手元に無ければ「無い」。
  func testAPullRequestBranchMissingOnOriginIsNotFound() {
    XCTAssertEqual(
      plan(.branch(name: "feat", pullRequest: 9, remotes: ["origin"])),
      .unavailable(.notFound("feat")))
  }

  /// Issue のブランチは、origin 以外の remote にだけ在るとは言えないので、手元に無ければ作る。
  func testAnIssueBranchMissingLocallyIsCreatedEvenWithAnotherRemote() {
    XCTAssertEqual(
      plan(.branch(name: "issue/221", pullRequest: nil, remotes: ["origin", "upstream"])),
      .create(name: "issue/221"))
  }
}
