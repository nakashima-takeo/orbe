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

  func openRepo() throws -> GitRepo {
    var repo: GitRepo?
    GitRepo.open(cwd: root) { repo = $0.repo }
    XCTAssertTrue(waitUntil(20) { repo != nil })
    return try XCTUnwrap(repo)
  }

  func testEditorQueriesOpenOnceAndKeepsOnlyTheMatchingHead() throws {
    addRemote("origin", "me/r")
    try answer("me/r", found: "me/r")
    XCTAssertTrue(git(["branch", "feat"]).isSuccess)
    try serveBranchPullRequests(
      "feat", state: .open,
      "["
        + [
          branchPR(9, head: "feat", state: "OPEN", from: "stranger/r"),
          branchPR(7, head: "feat", state: "OPEN", from: "me/r"),
        ].joined(separator: ",") + "]")

    let found = try lookup(["feat"])

    let ref = GitHubBranchRef(repo: mine, branch: "feat")
    XCTAssertEqual(found.ledger?.repository(forPushRemote: nil), .github(mine))
    guard case .gitHub(ref, .success(let pullRequests))? = found.branches["feat"] else {
      return XCTFail("GitHub のブランチと決まり、PR の一覧が返る: \(String(describing: found.branches["feat"]))")
    }
    XCTAssertEqual(pullRequests.map(\.number), [7])
    XCTAssertEqual(calls("P"), ["me/r me:feat open"])
  }

  func testEditorFailsAfterOneOpenQueryAtTheLimit() throws {
    addRemote("origin", "me/r")
    try answer("me/r", found: "me/r")
    XCTAssertTrue(git(["branch", "feat"]).isSuccess)
    try serveTruncatedPullRequests("feat")

    let found = try lookup(["feat"])

    XCTAssertEqual(calls("P"), ["me/r me:feat open"])
    XCTAssertEqual(
      found.branches["feat"],
      .gitHub(GitHubBranchRef(repo: mine, branch: "feat"), pullRequests: .failure(.reason(""))))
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
    try serveUnreachablePullRequests("feat", state: .open)

    let found = try lookup(["feat", "other"])

    XCTAssertEqual(
      found.branches["feat"],
      .gitHub(GitHubBranchRef(repo: mine, branch: "feat"), pullRequests: .failure(.unreachable)))
    XCTAssertEqual(
      found.branches["other"],
      .gitHub(GitHubBranchRef(repo: mine, branch: "other"), pullRequests: .success([])))
  }

  func testEditorQueriesOpenOncePerForkAndParentAndMergesByCreation() throws {
    addRemote("origin", "me/r")
    try answer("me/r", found: "me/r", parent: "up/r")
    XCTAssertTrue(git(["branch", "feat"]).isSuccess)
    try serveBranchPullRequests(
      "feat", in: "me/r", state: .open,
      "["
        + [
          branchPR(
            5, head: "feat", state: "OPEN", from: "me/r", createdAt: "2026-03-01T00:00:00Z"),
          branchPR(
            3, head: "feat", state: "OPEN", from: "me/r", createdAt: "2026-01-01T00:00:00Z"),
        ].joined(separator: ",") + "]")
    try serveBranchPullRequests(
      "feat", in: "up/r", state: .open,
      "["
        + [
          branchPR(9, head: "feat", state: "OPEN", from: "me/r", createdAt: "2026-02-01T00:00:00Z"),
          branchPR(
            8, head: "feat", state: "OPEN", from: "stranger/r", createdAt: "2026-01-15T00:00:00Z"),
        ].joined(separator: ",") + "]")

    let found = try lookup(["feat"])

    XCTAssertEqual(calls("P").sorted(), ["me/r me:feat open", "up/r me:feat open"])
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
      "feat", in: "up/r", state: .open,
      "[" + branchPR(9, head: "feat", state: "OPEN", from: "me/r") + "]")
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
        try serveBranchPullRequests(branch, in: answering, state: .open, "[\(pr)]")
      }
      try serveUnreachablePullRequests(offline, in: failing, state: .open)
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

  func testThePullRequestCreationURL() {
    XCTAssertEqual(
      GitHubBranchRef(repo: mine, branch: "feat/a#1").pullRequestCreationURL?.absoluteString,
      "https://github.com/me/r/pull/new/feat/a%231")
  }
}

extension WorktreePaletteRemoteLedgerProviderTests {
  func addCachedGoneWorktree(_ head: GitHubBranchRef, key: String) throws {
    let branch = head.branch
    _ = try addWorktree("wt-\(branch)", branch: branch)
    XCTAssertTrue(git(["config", "branch.\(branch).remote", "origin"]).isSuccess)
    XCTAssertTrue(git(["config", "branch.\(branch).merge", "refs/heads/\(branch)"]).isSuccess)
    GitHubCache.shared.setBranchPullRequests([], head: head, for: key)
  }

  func testCleanKeepsBothOpenAndMergedPRsWithTheSameNumberAcrossForkAndParent() throws {
    addRemote("origin", "me/old")
    XCTAssertTrue(
      git(["remote", "add", "upstream", "https://github.company.com/private/r.git"]).isSuccess)
    try answer("me/old", found: "me/r", parent: "up/r")
    _ = try addWorktree("wt-feat", branch: "feat")
    func pr(_ number: Int, _ state: String, _ date: String) -> String {
      branchPR(number, head: "feat", state: state, from: "me/r", createdAt: date + "T00:00:00Z")
    }
    try serveBranchPullRequests(
      "feat", in: "me/r",
      "[\(pr(3, "MERGED", "2026-03-04")),\(pr(1, "CLOSED", "2026-03-01"))]")
    try serveBranchPullRequests(
      "feat", in: "up/r",
      "[\(pr(9, "MERGED", "2026-03-03")),\(pr(3, "OPEN", "2026-03-02"))]")
    let (model, provider) = makeProvider()

    provider.load()
    XCTAssertTrue(
      waitUntil(20) {
        provider.landedBranchPRs["feat"] != nil && model.classification != nil
          && !model.classificationPending
      })

    XCTAssertEqual(calls("R"), ["me/old"])
    XCTAssertEqual(calls("P").sorted(), ["me/r me:feat all", "up/r me:feat all"])
    let prs = try XCTUnwrap(provider.landedBranchPRs["feat"])
    XCTAssertEqual(prs.map(\.number), [3, 9, 3, 1])
    XCTAssertEqual(prs.map(\.state), ["MERGED", "MERGED", "OPEN", "CLOSED"])
    let row = try XCTUnwrap(model.classification?.first { $0.branch == "feat" })
    XCTAssertEqual(row.group, .caution)
    XCTAssertTrue(row.vocabulary.contains(.openPR(3)))
    XCTAssertTrue(row.vocabulary.contains(.mergedPR(3, base: "main")))
  }

  func testCleanForkTruncationTakesPriorityOverFailureAndClearsTheCache() throws {
    addRemote("origin", "me/r")
    try answer("me/r", found: "me/r", parent: "up/r")
    let key = try openRepo().commonDir
    let head = GitHubBranchRef(repo: mine, branch: "feat")
    let offline = GitHubBranchRef(repo: mine, branch: "offline")
    for ref in [head, offline] {
      _ = try addWorktree("wt-\(ref.branch)", branch: ref.branch)
      GitHubCache.shared.setBranchPullRequests([], head: ref, for: key)
    }
    try serveUnreachablePullRequests("feat", in: "me/r")
    try serveTruncatedPullRequests("feat", in: "up/r")
    try serveUnreachablePullRequests("offline", in: "up/r")
    let (_, provider) = makeProvider()

    provider.load()
    XCTAssertTrue(
      waitUntil(20) {
        provider.branchPRFetches.count == 2 && !provider.branchPRFetches.values.contains(.fetching)
      })

    XCTAssertEqual(provider.branchPRFetches[head], .failed(allowCache: false))
    XCTAssertEqual(provider.branchPRStates["feat"], .failed)
    XCTAssertEqual(provider.branchPRFetches[offline], .failed(allowCache: true))
    XCTAssertEqual(provider.branchPRStates["offline"], .loaded([]))
    XCTAssertEqual(GitHubCache.shared.entry(for: key)?.branchPullRequests, [offline: []])
    XCTAssertEqual(
      calls("P").sorted(),
      [
        "me/r me:feat all", "me/r me:offline all", "up/r me:feat all",
        "up/r me:feat open", "up/r me:offline all",
      ])
  }

  func testLateEmptyResultsCannotRestoreDiscardedOrReplaceNewerPRsOnReopen() throws {
    addRemote("origin", "me/r")
    try answer("me/r", found: "me/r")
    let key = try openRepo().commonDir
    let truncated = GitHubBranchRef(repo: mine, branch: "limit")
    let open = GitHubBranchRef(repo: mine, branch: "feat")
    for head in [truncated, open] {
      _ = try addWorktree("wt-\(head.branch)", branch: head.branch)
      GitHubCache.shared.setBranchPullRequests([], head: head, for: key)
    }
    let firstDirectory = try XCTUnwrap(ghDir)
    try gate("branch")
    let (_, first) = makeProvider()
    first.load()
    XCTAssertTrue(waitUntil(20) { self.calls("P").count == 2 })

    try stageGh()
    try serveTruncatedPullRequests("limit")
    try serveBranchPullRequests(
      "feat", "[\(branchPR(7, head: "feat", state: "OPEN", from: "me/r"))]")
    let (_, second) = makeProvider()
    second.load()
    let pr = GitHubBranchPR(
      number: 7, headRefName: "feat", state: "OPEN", baseRefName: "main", headRepository: mine)
    XCTAssertTrue(
      waitUntil(20) {
        second.branchPRFetches == [truncated: .failed(allowCache: false), open: .loaded([pr])]
      })
    XCTAssertEqual(GitHubCache.shared.entry(for: key)?.branchPullRequests, [open: [pr]])

    try ungate("branch", in: firstDirectory)
    XCTAssertTrue(
      waitUntil(20) { first.branchPRFetches == [truncated: .loaded([]), open: .loaded([])] })
    XCTAssertEqual(GitHubCache.shared.entry(for: key)?.branchPullRequests, [open: [pr]])

    try stageGh()
    try serveUnreachablePullRequests("limit")
    try serveUnreachablePullRequests("feat")
    try gate("branch")
    let (_, third) = makeProvider()
    third.load()
    XCTAssertTrue(waitUntil(20) { self.calls("P").count == 2 })
    XCTAssertEqual(third.branchPRStates["limit"], .fetching)
    XCTAssertEqual(third.branchPRStates["feat"], .loaded([pr]))
    try ungate("branch")
    XCTAssertTrue(waitUntil(20) { !third.branchPRFetches.values.contains(.fetching) })
    XCTAssertEqual(third.branchPRFetches[truncated], .failed(allowCache: true))
    XCTAssertEqual(third.branchPRFetches[open], .failed(allowCache: true))
    XCTAssertEqual(third.branchPRStates["limit"], .failed)
    XCTAssertEqual(third.branchPRStates["feat"], .loaded([pr]))
  }

  func testCleanDiscardsOnlyTheTruncatedHeadAndIgnoresLateCacheWrites() throws {
    addRemote("origin", "me/r")
    try answer("me/r", found: "me/r")
    let commonDir = try openRepo().commonDir
    let head = GitHubBranchRef(repo: mine, branch: "feat")
    let offline = GitHubBranchRef(repo: mine, branch: "offline")
    let cache = GitHubCache.shared
    for ref in [head, offline] { try addCachedGoneWorktree(ref, key: commonDir) }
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

  func testCleanUnchecksCachedSafeRowsWhenParentIsTruncatedOrHasAnOpenPR() throws {
    addRemote("origin", "me/r")
    try answer("me/r", found: "me/r", parent: "up/r")
    let key = try openRepo().commonDir
    for branch in ["limit", "feat"] {
      try addCachedGoneWorktree(GitHubBranchRef(repo: mine, branch: branch), key: key)
    }
    try serveTruncatedPullRequests("limit", in: "up/r")
    try serveBranchPullRequests(
      "feat", in: "up/r", "[\(branchPR(7, head: "feat", state: "OPEN", from: "me/r"))]")
    try gate("branch")
    let (model, provider) = makeProvider()

    provider.load()
    XCTAssertTrue(
      waitUntil(20) {
        self.calls("P").count == 4 && model.classification != nil && !model.classificationPending
      })
    XCTAssertEqual(model.clean.checkedRows.compactMap(\.branch).sorted(), ["feat", "limit"])

    try ungate("branch")
    XCTAssertTrue(waitUntil(20) { !provider.branchPRFetches.values.contains(.fetching) })
    let rows = model.clean.rows.filter { $0.group == .caution }
    XCTAssertEqual(rows.compactMap(\.branch).sorted(), ["feat", "limit"])
    XCTAssertTrue(rows.contains { $0.branch == "limit" && $0.chips.contains(.unverified) })
    XCTAssertTrue(rows.contains { $0.branch == "feat" && $0.chips.contains(.openPR(7)) })
    XCTAssertTrue(model.clean.checked.isEmpty)
    XCTAssertTrue(model.clean.requests().isEmpty)
  }
}
