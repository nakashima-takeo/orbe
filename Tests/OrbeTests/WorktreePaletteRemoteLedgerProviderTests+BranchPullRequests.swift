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
    try serveUnreachablePullRequests("feat")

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
    for (side, failing, answering) in [("fork", "me/r", "up/r"), ("parent", "up/r", "me/r")] {
      let offline = "offline-\(side)"
      let truncated = "truncated-\(side)"
      for branch in [offline, truncated] {
        XCTAssertTrue(git(["branch", branch]).isSuccess)
        let pr = branchPR(3, head: branch, state: "OPEN", from: mine.value)
        try serveBranchPullRequests(branch, in: answering, "[\(pr)]")
      }
      try serveUnreachablePullRequests(offline, in: failing)
      try serveTruncatedPullRequests(truncated, in: failing)

      let found = try lookup([offline, truncated])

      XCTAssertEqual(
        found.branches[offline],
        .gitHub(GitHubBranchRef(repo: mine, branch: offline), pullRequests: .failure(.unreachable)))
      XCTAssertEqual(
        found.branches[truncated],
        .gitHub(GitHubBranchRef(repo: mine, branch: truncated), pullRequests: .failure(.reason("")))
      )
    }
  }

  func testCleanDiscardsOnlyTheTruncatedHeadAndIgnoresLateCacheWrites() throws {
    addRemote("origin", "me/r")
    try answer("me/r", found: "me/r")
    let commonDir = try openRepo().commonDir
    let head = GitHubBranchRef(repo: mine, branch: "feat")
    let offline = GitHubBranchRef(repo: mine, branch: "offline")
    let cache = GitHubCache.shared
    for ref in [head, offline] {
      _ = try addWorktree("wt-\(ref.branch)", branch: ref.branch)
      XCTAssertTrue(git(["config", "branch.\(ref.branch).remote", "origin"]).isSuccess)
      XCTAssertTrue(
        git(["config", "branch.\(ref.branch).merge", "refs/heads/\(ref.branch)"]).isSuccess)
      cache.setBranchPullRequests([], head: ref, for: commonDir)
    }
    let other = GitHubBranchRef(repo: GitHubRepoName(nameWithOwner: "other/r"), branch: "feat")
    let pr = GitHubBranchPR(
      number: 7, headRefName: "feat", state: "OPEN", baseRefName: "main", headRepository: other.repo
    )
    cache.setBranchPullRequests([pr], head: other, for: commonDir)
    XCTAssertEqual(cache.entry(for: commonDir)?.branchPullRequests[head], [])
    try serveTruncatedPullRequests("feat")
    try serveUnreachablePullRequests("offline")
    let (model, provider) = makeProvider()

    provider.load()
    XCTAssertTrue(
      waitUntil(20) {
        provider.branchPRFetches.count == 2 && !provider.branchPRFetches.values.contains(.fetching)
          && model.classification != nil && !model.classificationPending
      })

    XCTAssertEqual(cache.entry(for: commonDir)?.branchPullRequests, [other: [pr], offline: []])
    XCTAssertEqual(provider.branchPRStates["offline"], .loaded([]))
    XCTAssertEqual(model.classification?.first { $0.branch == "offline" }?.group, .safe)
    XCTAssertEqual(provider.branchPRStates["feat"], .failed)

    cache.setBranchPullRequests([], head: head, for: commonDir)
    provider.rebuild()

    XCTAssertEqual(provider.branchPRStates["feat"], .failed)
    let row = try XCTUnwrap(model.classification?.first { $0.branch == "feat" })
    XCTAssertEqual(row.group, .caution)
    XCTAssertTrue(row.chips.contains(.unverified))
  }

  func testThePullRequestCreationURL() {
    XCTAssertEqual(
      GitHubBranchRef(repo: mine, branch: "feat/a#1").pullRequestCreationURL?.absoluteString,
      "https://github.com/me/r/pull/new/feat/a%231")
  }
}
