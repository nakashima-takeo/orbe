import OrbeTestSupport
import XCTest

@testable import Orbe

extension WorktreePaletteRemoteLedgerProviderTests {
  private func serveOrigin(_ repository: String, branches: [String]) throws
    -> LocalGitHubRemote
  {
    try LocalGitHubRemote(repository, branches: branches, in: root, scratch: dir.path)
  }

  private func holdFetch() throws {
    let gate = dir.appendingPathComponent("fetch-gate").path
    let wrapper = dir.appendingPathComponent("held-upload-pack").path
    try FileManager.default.createDirectory(atPath: gate, withIntermediateDirectories: true)
    try write(
      "#!/bin/sh\nwhile [ -d \"\(gate)\" ]; do sleep 0.05; done\nexec git-upload-pack \"$@\"\n",
      to: wrapper)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapper)
    XCTAssertTrue(git(["config", "remote.origin.uploadpack", wrapper]).isSuccess)
  }

  private func releaseFetch() throws {
    try FileManager.default.removeItem(at: dir.appendingPathComponent("fetch-gate"))
  }

  private func load() -> WorktreeRepoFacts {
    let (_, provider) = makeProvider()
    provider.load()
    XCTAssertTrue(waitUntil(20) { provider.facts.hasLandedGit }, "前提: 一覧が届く")
    return provider.facts
  }

  private func pullRequest(_ number: Int, head: GitHubBranchRef) -> WorktreeBranchSubject {
    .pullRequest(number: number, head: head)
  }

  private func issue(_ repository: String, _ number: Int) throws -> WorktreeBranchSubject {
    .issue(try XCTUnwrap(GitHubItemID(repo: repository, number: number)))
  }

  func testAPullRequestBranchOnlyOnTheServerWaitsForTheFetchThenOpensIt() throws {
    let origin = try serveOrigin("me/r", branches: ["feat"])
    try answer("me/r", found: "me/r")
    try holdFetch()
    let facts = load()
    let subject = pullRequest(230, head: GitHubBranchRef(repo: mine, branch: "feat"))

    XCTAssertFalse(facts.remoteFetchLanded, "前提: fetch はまだ着地していない")
    XCTAssertEqual(facts.branchPlanner.plan(for: subject), .pending, "手元に無いブランチは fetch の着地まで決めない")

    try releaseFetch()

    XCTAssertTrue(waitUntil(20) { facts.branchPlanner.plan(for: subject) != .pending })
    XCTAssertTrue(origin.wasFetched, "前提: fetch はローカルの origin で済んだ")
    XCTAssertEqual(
      facts.branchPlanner.plan(for: subject),
      .open(
        .remoteBranch(GitRemoteBranchRef(remote: "origin", branch: "feat"), existingWorktree: nil)),
      "届いたブランチを開く")
  }

  func testALocalHeadBranchWaitsForTheCanonicalNameThenOpensIt() throws {
    addRemote("origin", "me/r")
    try answer("me/r", found: "me/r")
    try gate("resolve")
    XCTAssertTrue(git(["branch", "docs/readme-en"]).isSuccess)
    let facts = load()
    let subject = pullRequest(230, head: GitHubBranchRef(repo: mine, branch: "docs/readme-en"))
    XCTAssertTrue(waitUntil(20) { calls("R").contains("me/r") }, "前提: 正式名を問い合わせている")
    XCTAssertEqual(facts.branchPlanner.plan(for: subject), .pending, "正式名が届くまで決めない")

    try ungate("resolve")

    XCTAssertTrue(waitUntil(20) { facts.branchPlanner.plan(for: subject) != .pending })
    XCTAssertEqual(
      facts.branchPlanner.plan(for: subject), .open(.localBranch(name: "docs/readme-en")))
  }

  func testWithoutGhAPullRequestDoesNotUseTheSameNamedBranchButAnIssueUsesItsBranchByName() throws {
    addRemote("origin", "me/r")
    ShellPATH.shared = ShellPATH(probe: { "/usr/bin:/bin" })
    XCTAssertTrue(git(["branch", "docs/readme-en"]).isSuccess)
    XCTAssertTrue(git(["branch", "issue/221"]).isSuccess)
    let facts = load()
    let pullRequest = pullRequest(
      230, head: GitHubBranchRef(repo: mine, branch: "docs/readme-en"))
    let issue = try issue("me/r", 221)

    XCTAssertTrue(
      waitUntil(20) {
        facts.remoteFetchLanded && facts.branchPlanner.plan(for: pullRequest) != .pending
          && facts.branchPlanner.plan(for: issue) != .pending
      })

    XCTAssertEqual(
      facts.branchPlanner.plan(for: pullRequest),
      .unavailable(.localBranchUnverified("docs/readme-en")),
      "PR: 同名のブランチを使わない")
    XCTAssertEqual(
      facts.branchPlanner.plan(for: issue), .open(.localBranch(name: "issue/221")), "Issue: 名前で決まる")
  }

  func testAnIssueMatchedOnlyByTheCanonicalNameWaitsForItThenCreatesItsBranch() throws {
    addRemote("origin", "me/old-name")
    try answer("me/old-name", found: "me/r")
    try gate("resolve")
    let facts = load()
    let subject = try issue("me/r", 221)
    XCTAssertTrue(waitUntil(20) { calls("R").contains("me/old-name") }, "前提: 正式名を問い合わせている")
    XCTAssertEqual(facts.branchPlanner.plan(for: subject), .pending, "正式名が届くまで決めない")

    try ungate("resolve")

    XCTAssertTrue(
      waitUntil(20) {
        facts.remoteFetchLanded && facts.branchPlanner.plan(for: subject) != .pending
      })
    XCTAssertEqual(facts.branchPlanner.plan(for: subject), .create(name: "issue/221"))
  }
}
