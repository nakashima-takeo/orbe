import XCTest

@testable import Orbe

final class WorktreeBranchPlanTests: OrbeTestCase {
  private func planner(
    remotes: [String: String] = [:], local: [String] = [], remote: [String] = [],
    worktrees: [GitWorktree] = [], fetchLanded: Bool = true
  ) -> WorktreeBranchPlanner {
    let names = remotes.values.map(GitHubRepoName.init(nameWithOwner:))
    return WorktreeBranchPlanner(
      worktrees: worktrees,
      localBranches: local.map { GitBranch(name: $0, relativeDate: "now", upstream: nil) },
      remoteBranches: remote.compactMap { name in
        GitRemoteBranchRef.matching(name, in: remotes.keys).map {
          GitRemoteBranch(ref: $0, relativeDate: "now")
        }
      },
      remoteFetchLanded: fetchLanded,
      remoteListing: .read(remotes.mapValues { "https://github.com/\($0).git" }),
      pushDefaultRemote: nil, gitHubState: .ready,
      repositoryNames: Dictionary(uniqueKeysWithValues: names.map { ($0, .found($0)) }),
      worktreeTemplate: "~/wt/{slug}", repoPath: NSHomeDirectory() + "/src/r")
  }

  private func plan(_ target: WorktreeBranchTarget) -> WorktreeBranchPlan {
    planner().plan(for: target)
  }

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
      .open(
        .remoteBranch(
          GitRemoteBranchRef(remote: "upstream", branch: "issue/12"), existingWorktree: nil)),
      "Issue のリポジトリにだけあれば、それを開く")
    XCTAssertEqual(
      planner(remotes: fork, remote: ["origin/issue/12", "upstream/issue/12"]).plan(for: issue),
      .open(
        .remoteBranch(
          GitRemoteBranchRef(remote: "origin", branch: "issue/12"), existingWorktree: nil)),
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

  func testIssueAndPullRequestOpenTheWorktreeHoldingABranchInProgress() throws {
    let id = try XCTUnwrap(GitHubItemID(repo: "org/r", number: 83))
    let head = GitHubBranchRef(repo: id.repo, branch: "issue/83")
    let worktree = GitWorktree(
      path: "/wt/topic", branchState: .inProgress(head.branch), head: "1", isMain: false)
    let plans = planner(
      remotes: ["origin": "org/r"], local: [head.branch], remote: ["origin/issue/83"],
      worktrees: [worktree], fetchLanded: false)

    XCTAssertEqual(plans.plan(for: .issue(id)), .open(.directory(path: worktree.path)))
    XCTAssertEqual(
      plans.plan(for: .pullRequest(number: 84, head: head)), .open(.directory(path: worktree.path)))
  }

  func testAPrunableWorktreeIsNotADestination() throws {
    let issue = WorktreeBranchSubject.issue(
      try XCTUnwrap(GitHubItemID(repo: "org/r", number: 83)))
    let branch = "issue/83"
    for state in [GitWorktreeBranch.checkedOut(branch), .inProgress(branch)] {
      let lost = GitWorktree(
        path: "/wt/lost", branchState: state, head: "1", isMain: false, isPrunable: true)
      let present = GitWorktree(path: "/wt/present", branch: branch, head: "1", isMain: false)
      let destination = { (worktrees: [GitWorktree]) in
        self.planner(remotes: ["origin": "org/r"], local: [branch], worktrees: worktrees)
          .plan(for: issue)
      }
      XCTAssertEqual(destination([lost]), .open(.localBranch(name: branch)))
      XCTAssertEqual(destination([lost, present]), .open(.directory(path: present.path)))
    }
  }

  func testPullRequestRequiresLocalIdentityToOpenAnExistingWorktree() throws {
    let id = try XCTUnwrap(GitHubItemID(repo: "alice/r", number: 83))
    let head = GitHubBranchRef(repo: id.repo, branch: "issue/83")
    let pr = WorktreeBranchSubject.pullRequest(number: 84, head: head)
    let worktree = GitWorktree(
      path: "/wt/topic", branchState: .inProgress(head.branch), head: "1", isMain: false)
    let remotes = ["origin": "me/r", "alice": "alice/r"]
    let remote = ["alice/issue/83"]
    let plans = planner(remotes: remotes, remote: remote, worktrees: [worktree])

    XCTAssertEqual(plans.plan(for: pr), .unavailable(.localBranchUnverified(head.branch)))
    XCTAssertEqual(plans.plan(for: .issue(id)), .open(.directory(path: worktree.path)))
    XCTAssertEqual(
      planner(remotes: ["origin": "me/r"], worktrees: [worktree]).plan(for: pr),
      .unavailable(.noRemote(id.repo)))
    XCTAssertEqual(
      planner(remotes: remotes, remote: remote).plan(for: pr),
      .open(
        .remoteBranch(
          GitRemoteBranchRef(remote: "alice", branch: head.branch), existingWorktree: nil)))
  }

  func testAPullRequestBranchOnlyOnAnotherRemoteOpensThatRemotesBranch() {
    XCTAssertEqual(
      plan(.branch(name: "feat", pullRequest: 9, remotes: ["origin", "upstream"])),
      .open(
        .remoteBranch(
          GitRemoteBranchRef(remote: "upstream", branch: "feat"), existingWorktree: nil)))
  }

  func testAPullRequestBranchMissingOnOriginIsNotFound() {
    XCTAssertEqual(
      plan(.branch(name: "feat", pullRequest: 9, remotes: ["origin"])),
      .unavailable(.notFound("feat")))
  }

  func testAnIssueBranchMissingLocallyIsCreatedEvenWithAnotherRemote() {
    XCTAssertEqual(
      plan(.branch(name: "issue/221", pullRequest: nil, remotes: ["origin", "upstream"])),
      .create(name: "issue/221"))
  }

  func testSlashedRemoteBranchesAndHEADSuffixArePlannedWithStructuredRefs() throws {
    let remotes = ["origin": "me/r", "team/upstream": "org/r"]
    let issue = WorktreeBranchSubject.issue(
      try XCTUnwrap(GitHubItemID(repo: "org/r", number: 12)))
    let headPR = GitHubBranchRef(
      repo: GitHubRepoName(nameWithOwner: "org/r"), branch: "release/HEAD")

    XCTAssertEqual(
      planner(remotes: remotes, remote: ["team/upstream/issue/12"]).plan(for: issue),
      .open(
        .remoteBranch(
          GitRemoteBranchRef(remote: "team/upstream", branch: "issue/12"), existingWorktree: nil)))
    XCTAssertEqual(
      planner(remotes: remotes, remote: ["team/upstream/release/HEAD"], fetchLanded: false)
        .plan(for: .pullRequest(number: 9, head: headPR)),
      .open(
        .remoteBranch(
          GitRemoteBranchRef(remote: "team/upstream", branch: "release/HEAD"),
          existingWorktree: nil)),
      "既存のリモートブランチは fetch 着地前でも構造化参照で開く")
    XCTAssertEqual(
      planner(remotes: remotes, remote: []).plan(for: .pullRequest(number: 9, head: headPR)),
      .open(
        .remoteBranch(
          GitRemoteBranchRef(remote: "team/upstream", branch: "release/HEAD"),
          existingWorktree: nil)),
      "未 fetch の別 remote の PR も構造化参照で開く")
  }
}
