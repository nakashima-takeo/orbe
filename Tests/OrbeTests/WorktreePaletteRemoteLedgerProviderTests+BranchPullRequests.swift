import OrbeTestSupport
import XCTest

@testable import Orbe

extension WorktreePaletteRemoteLedgerProviderTests {
  private func lookup(_ branches: Set<String>, cache: GitHubCache = GitHubCache()) throws
    -> GitHubBranchPullRequests
  {
    let repo = try openRepo()
    var found: GitHubBranchPullRequests?
    GitHubBranchPullRequestLookup(gitHub: GitHubCLI(), cache: cache).lookup(
      repo, branches: branches
    ) { found = $0 }
    XCTAssertTrue(waitUntil(20) { found != nil })
    return try XCTUnwrap(found)
  }

  private func openRepo() throws -> GitRepo {
    var repo: GitRepo?
    GitRepo.open(cwd: root) { repo = $0 }
    XCTAssertTrue(waitUntil(20) { repo != nil })
    return try XCTUnwrap(repo)
  }

  func testTheBranchAnswersItsIdentityAndOnlyItsOwnPullRequests() throws {
    addRemote("origin", "me/r")
    try answer("me/r", found: "me/r")
    XCTAssertTrue(git(["branch", "feat"]).isSuccess)
    try serveBranchPullRequests(
      "feat",
      "["
        + [
          branchPR(9, head: "feat", state: "OPEN", from: "stranger/r"),
          branchPR(8, head: "feat", state: "CLOSED", from: "me/r"),
          branchPR(7, head: "feat", state: "OPEN", from: "me/r"),
        ].joined(separator: ",") + "]")

    let found = try lookup(["feat"])

    let ref = GitHubBranchRef(repo: mine, branch: "feat")
    XCTAssertEqual(found.ledger?.repository(forPushRemote: nil), .github(mine))
    guard case .gitHub(ref, .success(let pullRequests))? = found.branches["feat"] else {
      return XCTFail("GitHub のブランチと決まり、PR の一覧が返る: \(String(describing: found.branches["feat"]))")
    }
    XCTAssertEqual(pullRequests.map(\.number), [8, 7])
    XCTAssertEqual(calls("P"), ["me/r me:feat"])
  }

  func testANonGitHubRepositoryIsNotGitHub() throws {
    XCTAssertTrue(git(["remote", "add", "origin", "https://gitlab.com/me/r.git"]).isSuccess)
    XCTAssertTrue(git(["branch", "feat"]).isSuccess)

    let found = try lookup(["feat"])

    XCTAssertNil(found.ledger)
    XCTAssertEqual(
      found.branches["feat"], GitHubBranchPullRequests.Branch.unavailable(.notGitHub))
    XCTAssertTrue(calls("H").isEmpty, "PR は問い合わせない")
  }

  func testABranchPushedToAnUnverifiedRemoteIsUnverified() throws {
    addRemote("origin", "me/r")
    try answer("me/r", found: "me/r")
    addRemote("gone", "me/gone")
    try answerNotFound("me/gone")
    XCTAssertTrue(git(["branch", "feat"]).isSuccess)
    XCTAssertTrue(git(["config", "branch.feat.pushRemote", "gone"]).isSuccess)

    let found = try lookup(["feat"])

    XCTAssertEqual(
      found.branches["feat"], GitHubBranchPullRequests.Branch.unavailable(.unverified))
    XCTAssertTrue(calls("H").isEmpty, "PR は問い合わせない")
  }

  func testAFailedQueryCarriesTheFailureForThatBranchOnly() throws {
    addRemote("origin", "me/r")
    try answer("me/r", found: "me/r")
    XCTAssertTrue(git(["branch", "feat"]).isSuccess)
    XCTAssertTrue(git(["branch", "other"]).isSuccess)
    try serveBranchPullRequests("feat", "")
    let branchFile = ghDir.appendingPathComponent("branch/feat").path
    try write("error connecting to api.github.com\n", to: branchFile + ".stderr")
    try write("1", to: branchFile + ".exit")

    let found = try lookup(["feat", "other"])

    XCTAssertEqual(
      found.branches["feat"],
      .gitHub(GitHubBranchRef(repo: mine, branch: "feat"), pullRequests: .failure(.unreachable)))
    XCTAssertEqual(
      found.branches["other"],
      .gitHub(GitHubBranchRef(repo: mine, branch: "other"), pullRequests: .success([])))
  }

  func testAForkBranchAlsoAsksTheParentAndMergesByCreation() throws {
    addRemote("origin", "me/r")
    try answer("me/r", found: "me/r", parent: "up/r")
    XCTAssertTrue(git(["branch", "feat"]).isSuccess)
    try serveBranchPullRequests(
      "feat", in: "me/r",
      "["
        + [
          branchPR(
            5, head: "feat", state: "CLOSED", from: "me/r", createdAt: "2026-03-01T00:00:00Z"),
          branchPR(
            3, head: "feat", state: "CLOSED", from: "me/r", createdAt: "2026-01-01T00:00:00Z"),
        ].joined(separator: ",") + "]")
    try serveBranchPullRequests(
      "feat", in: "up/r",
      "["
        + [
          branchPR(9, head: "feat", state: "OPEN", from: "me/r", createdAt: "2026-02-01T00:00:00Z"),
          branchPR(
            8, head: "feat", state: "OPEN", from: "stranger/r", createdAt: "2026-01-15T00:00:00Z"),
        ].joined(separator: ",") + "]")

    let found = try lookup(["feat"])

    XCTAssertEqual(Set(calls("P")), ["me/r me:feat", "up/r me:feat"])
    guard case .gitHub(_, .success(let pullRequests))? = found.branches["feat"] else {
      return XCTFail("PR の一覧が返る: \(String(describing: found.branches["feat"]))")
    }
    XCTAssertEqual(pullRequests.map(\.number), [5, 9, 3])
  }

  func testTheLookupLeavesTheCleansCachedPullRequestsAlone() throws {
    addRemote("origin", "me/r")
    try answer("me/r", found: "me/r", parent: "up/r")
    XCTAssertTrue(git(["branch", "feat"]).isSuccess)
    try serveBranchPullRequests(
      "feat", in: "up/r", "[" + branchPR(9, head: "feat", state: "MERGED", from: "me/r") + "]")
    let cache = GitHubCache()
    let commonDir = try openRepo().commonDir
    let cleans = [
      GitHubBranchPR(
        number: 4, headRefName: "feat", state: "OPEN", baseRefName: "main", headRepository: mine,
        url: "https://github.com/me/r/pull/4")
    ]
    let head = GitHubBranchRef(repo: mine, branch: "feat")
    cache.setBranchPullRequests(cleans, head: head, for: commonDir)

    _ = try lookup(["feat"], cache: cache)

    XCTAssertEqual(cache.entry(for: commonDir)?.branchPullRequests, [head: cleans])
  }

  func testAFailedQueryOnEitherSideFailsTheForkBranch() throws {
    addRemote("origin", "me/r")
    try answer("me/r", found: "me/r", parent: "up/r")
    XCTAssertTrue(git(["branch", "feat"]).isSuccess)
    for (failing, answering) in [("me/r", "up/r"), ("up/r", "me/r")] {
      let failingFile = ghDir.appendingPathComponent(
        "branch/\(failing.replacingOccurrences(of: "/", with: "__"))__feat"
      ).path
      let answeringFile = ghDir.appendingPathComponent(
        "branch/\(answering.replacingOccurrences(of: "/", with: "__"))__feat"
      ).path
      for leftover in [answeringFile + ".stderr", answeringFile + ".exit"] {
        try? FileManager.default.removeItem(atPath: leftover)
      }
      try serveBranchPullRequests(
        "feat", in: answering, "[" + branchPR(3, head: "feat", state: "OPEN", from: "me/r") + "]")
      try write("", to: failingFile)
      try write("error connecting to api.github.com\n", to: failingFile + ".stderr")
      try write("1", to: failingFile + ".exit")

      let found = try lookup(["feat"])

      XCTAssertEqual(
        found.branches["feat"],
        .gitHub(GitHubBranchRef(repo: mine, branch: "feat"), pullRequests: .failure(.unreachable)),
        "\(failing) の問い合わせが失敗")
    }
  }

  func testThePullRequestCreationURL() {
    XCTAssertEqual(
      GitHubBranchRef(repo: mine, branch: "feat/a#1").pullRequestCreationURL?.absoluteString,
      "https://github.com/me/r/pull/new/feat/a%231")
  }
}
