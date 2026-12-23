import XCTest

@testable import Orbe

/// Issue・PR のブランチを、手元のどのブランチとして開くか、新しく作るか、扱えないかを決める規則
/// （`WorktreeBranchPlanner.plan(for:)`）。PR のブランチは、手元に無くても origin 以外の remote にあれば、その remote の
/// ブランチを開く（作成の直前に fetch する）。
///
/// 壊れると何が起きるか: origin を自分の fork にして本体を upstream に登録したクローンで、まだ fetch していない upstream の
/// PR が「開けない」になる。逆に origin の PR で手元に無いブランチを開こうとして、作成が「ブランチが無い」で失敗する。
/// fork の構成で、自分の fork に push 済みの `issue/<N>` でなく、本体や同僚の fork の同名のブランチで作業が始まる。
/// fork の main から出た PR で、自分の main の worktree が開く。自分の remote に無いリポジトリの Issue で、無関係な
/// ブランチから worktree ができる。
final class WorktreeBranchPlanTests: OrbeTestCase {
  /// `remotes` は remote 名 → GitHub の正式名。
  private func planner(
    remotes: [String: String] = [:], local: [String] = [], remote: [String] = [],
    worktrees: [GitWorktree] = [], fetchLanded: Bool = true
  ) -> WorktreeBranchPlanner {
    let names = remotes.values.map(GitHubRepoName.init(nameWithOwner:))
    return WorktreeBranchPlanner(
      worktrees: worktrees,
      localBranches: local.map { GitBranch(name: $0, relativeDate: "now", upstream: nil) },
      remoteBranches: remote.map { GitBranch(name: $0, relativeDate: "now", upstream: nil) },
      remoteFetchLanded: fetchLanded,
      remoteListing: .read(remotes.mapValues { "https://github.com/\($0).git" }),
      pushDefaultRemote: nil, gitHubState: .ready,
      repositoryNames: Dictionary(uniqueKeysWithValues: names.map { ($0, .found($0)) }),
      worktreeTemplate: "~/wt/{slug}", repoPath: NSHomeDirectory() + "/src/r")
  }

  private func plan(_ target: WorktreeBranchTarget) -> WorktreeBranchPlan {
    planner().plan(for: target)
  }

  /// Issue のブランチは、自分が push する origin → Issue のリポジトリを指す remote の順に探し、ほかの remote（同僚の
  /// fork）にだけあるものは開かない。origin に無いと決まるのは、パレットを開いたときの fetch が着地した後。PR の
  /// ブランチは、同じ名前のローカルブランチが別のリポジトリのものなら開かない。
  func testAnIssueOrPullRequestOpensOnlyItsOwnBranch() throws {
    let issue = WorktreeBranchSubject.issue(
      try XCTUnwrap(GitHubItemID(repo: "org/r", number: 12)))
    let fork = ["origin": "me/r", "upstream": "org/r"]
    XCTAssertEqual(
      planner(remotes: ["origin": "me/r"]).plan(for: issue),
      .unavailable(.noRemote(GitHubRepoName(nameWithOwner: "org/r"))),
      "リポジトリを指す remote が無い")
    XCTAssertEqual(
      planner(remotes: fork, remote: ["upstream/issue/12"]).plan(for: issue),
      .open(.remoteBranch(name: "upstream/issue/12", existingWorktree: nil)),
      "Issue のリポジトリにだけあれば、それを開く")
    XCTAssertEqual(
      planner(remotes: fork, remote: ["origin/issue/12", "upstream/issue/12"]).plan(for: issue),
      .open(.remoteBranch(name: "origin/issue/12", existingWorktree: nil)),
      "push 先にもあれば、push 先のほうを開く")
    XCTAssertEqual(
      planner(remotes: fork, remote: ["upstream/issue/12"], fetchLanded: false).plan(for: issue),
      .pending, "fetch の着地で push 先に現れうるので、まだ決めない")
    XCTAssertEqual(
      planner(remotes: fork.merging(["bob": "bob/r"]) { $1 }, remote: ["bob/issue/12"])
        .plan(for: issue),
      .unavailable(.cannotCreate("issue/12")), "同僚の fork のブランチは開かない")

    let main = GitHubBranchRef(repo: GitHubRepoName(nameWithOwner: "alice/r"), branch: "main")
    XCTAssertEqual(
      planner(
        remotes: ["origin": "me/r", "alice": "alice/r"], local: ["main"],
        worktrees: [GitWorktree(path: "/src/r", branch: "main", head: "0", isMain: true)]
      ).plan(for: .pullRequest(number: 9, head: main)),
      .unavailable(.localBranchUnverified("main")), "fork の main は、自分の main とは別のブランチ")
    XCTAssertEqual(
      planner().plan(for: .pullRequest(number: 9, head: nil)), .unavailable(.headRepositoryGone))
  }

  func testAPullRequestBranchOnlyOnAnotherRemoteOpensThatRemotesBranch() {
    XCTAssertEqual(
      plan(.branch(name: "feat", pullRequest: 9, remotes: ["origin", "upstream"])),
      .open(.remoteBranch(name: "upstream/feat", existingWorktree: nil)))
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
