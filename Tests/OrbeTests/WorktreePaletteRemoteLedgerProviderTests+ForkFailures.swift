import OrbeTestSupport
import XCTest

@testable import Orbe

extension WorktreePaletteRemoteLedgerProviderTests {
  func testCleanDiscardsCachedPRsWhenEitherRepositoryFindsAnOpenPRAndTheOtherFails() throws {
    addRemote("origin", "me/r")
    try answer("me/r", found: "me/r", parent: "up/r")
    let key = try openRepo().commonDir
    let cache = GitHubCache.shared
    let fork = GitHubBranchRef(repo: mine, branch: "fork")
    let parent = GitHubBranchRef(repo: mine, branch: "parent")
    try addCachedGoneWorktree(fork, key: key)
    _ = try addWorktree("wt-parent", branch: parent.branch)
    let merged = GitHubBranchPR(
      number: 1, headRefName: parent.branch, state: "MERGED", baseRefName: "main",
      headRepository: mine)
    cache.setBranchPullRequests([merged], head: parent, for: key)
    for (head, answering, failing) in [(fork, "me/r", "up/r"), (parent, "up/r", "me/r")] {
      let pr = branchPR(7, head: head.branch, state: "OPEN", from: mine.value)
      try serveBranchPullRequests(head.branch, in: answering, "[\(pr)]")
      try serveUnreachablePullRequests(head.branch, in: failing)
    }
    try gate("branch")
    let (model, provider) = makeProvider()

    provider.load()
    XCTAssertTrue(
      waitUntil(20) {
        self.calls("P").count == 4 && model.classification != nil && !model.classificationPending
      })
    XCTAssertEqual(model.clean.checkedRows.compactMap(\.branch).sorted(), ["fork", "parent"])

    try ungate("branch")
    XCTAssertTrue(waitUntil(20) { !provider.branchPRFetches.values.contains(.fetching) })
    XCTAssertEqual(cache.entry(for: key)?.branchPullRequests, [:])
    for head in [fork, parent] {
      XCTAssertEqual(provider.branchPRStates[head.branch], .failed)
      let row = try XCTUnwrap(model.clean.rows.first { $0.branch == head.branch })
      XCTAssertEqual(row.group, .caution)
      XCTAssertTrue(row.chips.contains(.unverified))
    }
    XCTAssertTrue(model.clean.checked.isEmpty)
    XCTAssertTrue(model.clean.requests().isEmpty)

    cache.setBranchPullRequests([], head: fork, for: key)
    provider.rebuild()
    XCTAssertEqual(provider.branchPRStates[fork.branch], .failed)
    XCTAssertTrue(model.clean.checked.isEmpty)
  }

  func testCleanUsesCachedPRsWhenOneRepositoryReturnsOnlyMergedPRsAndTheOtherFails() throws {
    addRemote("origin", "me/r")
    try answer("me/r", found: "me/r", parent: "up/r")
    let key = try openRepo().commonDir
    let head = GitHubBranchRef(repo: mine, branch: "feat")
    try addCachedGoneWorktree(head, key: key)
    try serveUnreachablePullRequests("feat", in: "me/r")
    let pr = branchPR(7, head: "feat", state: "MERGED", from: mine.value)
    try serveBranchPullRequests("feat", in: "up/r", "[\(pr)]")
    let (_, provider) = makeProvider()

    provider.load()
    XCTAssertTrue(waitUntil(20) { provider.branchPRFetches[head] == .failed(allowCache: true) })
    XCTAssertEqual(GitHubCache.shared.entry(for: key)?.branchPullRequests, [head: []])
    XCTAssertEqual(provider.branchPRStates["feat"], .loaded([]))
  }
}
