import OrbeTestSupport
import XCTest

@testable import Orbe

extension WorktreePaletteRemoteLedgerProviderTests {

  func testTriangularForkWorkflowLinksOwnPullRequestToTheRow() throws {
    addRemote("origin", "base/r")
    addRemote("mine", "me/r")
    try answer("base/r", found: "base/r")
    try answer("me/r", found: "me/r")
    XCTAssertTrue(git(["config", "remote.pushDefault", "mine"]).isSuccess)
    XCTAssertTrue(git(["update-ref", "refs/remotes/origin/main", "HEAD"]).isSuccess)
    let worktree = dir.appendingPathComponent("wt-topic").path
    XCTAssertTrue(git(["worktree", "add", "-q", "-b", "topic", worktree, "origin/main"]).isSuccess)
    try serveBranchPullRequests(
      "topic",
      "[\(branchPR(3, head: "topic", state: "OPEN", from: "me/r")),"
        + "\(branchPR(4, head: "topic", state: "OPEN", from: "base/r"))]")
    let (_, provider) = makeProvider()

    provider.load()
    XCTAssertTrue(
      waitUntil(20) {
        guard case .loaded = provider.branchPRStates["topic"] else { return false }
        return true
      })

    XCTAssertEqual(
      provider.branchPRStates["topic"],
      .loaded([
        GitHubBranchPR(
          number: 3, headRefName: "topic", state: "OPEN", baseRefName: "main",
          headRepository: mine)
      ]))
  }

  func testRowsPushingWhereGitHubCannotConfirmStayUnknownForClean() throws {
    addRemote("origin", "me/r")
    addRemote("gone", "gone/r")
    try answer("me/r", found: "me/r")
    try answerNotFound("gone/r")
    _ = try addWorktree("wt-a", branch: "a")
    XCTAssertTrue(git(["config", "branch.a.pushRemote", "gone"]).isSuccess)
    _ = try addWorktree("wt-u", branch: "u")
    XCTAssertTrue(git(["config", "branch.u.remote", "https://github.com/me/r.git"]).isSuccess)
    XCTAssertTrue(git(["config", "branch.u.merge", "refs/heads/u"]).isSuccess)
    _ = try addWorktree("wt-b", branch: "b")
    let heads = ["a", "u", "b"]
    for (index, head) in heads.enumerated() {
      try serveBranchPullRequests(
        head, "[\(branchPR(index + 1, head: head, state: "OPEN", from: "me/r"))]")
    }
    let (_, provider) = makeProvider()

    provider.load()
    XCTAssertTrue(
      waitUntil(20) {
        guard case .loaded = provider.branchPRStates["b"] else { return false }
        return true
      })

    XCTAssertEqual(provider.branchPRStates["a"], .failed, "確かめられない remote へ push する行")
    XCTAssertEqual(provider.branchPRStates["u"], .failed, "URL の remote へ push する行")
    XCTAssertEqual(calls("H"), ["me:b"], "push 先を確認できたブランチのみ取得")
    XCTAssertEqual(
      provider.branchPRStates["b"],
      .loaded([
        GitHubBranchPR(
          number: 3, headRefName: "b", state: "OPEN", baseRefName: "main", headRepository: mine)
      ]))
  }
}
