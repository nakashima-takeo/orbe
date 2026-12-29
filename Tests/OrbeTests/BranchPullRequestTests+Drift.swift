import OrbeTestSupport
import XCTest

@testable import Orbe

extension BranchPullRequestTests {
  func testTheDriftStaysCountedWhenOnlyTheBaseMoves() throws {
    let pullRequest = try watchAnOpenPullRequest()
    pumpMain(until: { pullRequest.drift == .inSync }, "一致")
    let state = try XCTUnwrap(pullRequest.state)
    let advanced = repo.git(["commit-tree", "main^{tree}", "-p", "main", "-m", "base"]).stdoutText
      .trimmingCharacters(in: .newlines)
    XCTAssertTrue(repo.git(["update-ref", "refs/heads/main", advanced]).isSuccess)
    content = pullRequestContent(base: advanced)
    state.reload()
    guard case .fetching = state.bounds else { return XCTFail("前提: 求め直している \(state.bounds)") }
    XCTAssertEqual(pullRequest.drift, .inSync, "求め直している間も消えない")
    pumpMain(
      until: {
        if case .ready(let ends, _) = state.bounds { ends.base == advanced } else { false }
      },
      "新しいベースで両端が揃う")
    XCTAssertEqual(pullRequest.drift, .inSync)
  }

  func testTheDriftStaysCountedWhenTheBoundsCannotBeResolved() throws {
    let pullRequest = try watchAnOpenPullRequest(head: "main")
    pumpMain(until: { pullRequest.drift == .diverged(ahead: 1, behind: 0) }, "手元が 1 つ先行")
    let state = try XCTUnwrap(pullRequest.state)
    content = pullRequestContent(base: String(repeating: "0", count: 40), head: "main")
    state.reload()
    pumpMain(
      until: { if case .failed(_, .commitsMissing) = state.bounds { true } else { false } },
      "両端が取れない")
    XCTAssertEqual(pullRequest.drift, .diverged(ahead: 1, behind: 0))
  }

  func testTheDriftFollowsThePullRequestAfterWatchingAgain() throws {
    let pullRequest = try watchAnOpenPullRequest()
    let root = RootFiles.shared(for: repo.root)
    pumpMain(until: { pullRequest.drift == .inSync }, "一致")
    pullRequest.endWatching()
    pullRequest.beginWatching()
    pumpMain(until: { self.lookups.count == 2 }, "前提: 見直して問い直した")
    let state = try XCTUnwrap(pullRequest.state)

    content = pullRequestContent(base: try commit("main"), head: "main")
    state.reload()
    pumpMain(until: { pullRequest.drift == .diverged(ahead: 1, behind: 0) }, "数え直す")
    XCTAssertTrue(root.isResolved, "前提: 根のサービスは持ったまま")
  }

  func testADriftInAShallowCloneIsOnlyADifferenceUntilItIsUnshallowed() throws {
    let bare = repo.addOrigin()
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-q", "--allow-empty", "-m", "pr"]).isSuccess)
    let head = repo.head()
    XCTAssertTrue(repo.git(["push", "-q", "origin", "feat"]).isSuccess)
    let base = try commit("main")
    let shallow = try TempGitRepo(name: "orbe-shallow", initialCommit: false)
    XCTAssertTrue(shallow.git(["remote", "add", "origin", "file://" + bare]).isSuccess)
    XCTAssertTrue(shallow.git(["fetch", "-q", "--depth", "1", "origin", "feat"]).isSuccess)
    XCTAssertTrue(shallow.git(["switch", "-q", "-c", "feat", head]).isSuccess)
    XCTAssertTrue(shallow.git(["commit", "-q", "--allow-empty", "-m", "local"]).isSuccess)
    repo = shallow
    content = pullRequestContent(base: base, head: head)
    answers["feat"] = .gitHub(
      GitHubBranchRef(repo: me, branch: "feat"), pullRequests: .success([pr(9, state: "OPEN")]))
    let pullRequest = watch()
    pumpMain(until: { pullRequest.drift == .differs }, "浅い間は数にしない")

    XCTAssertTrue(shallow.git(["fetch", "-q", "--unshallow", "origin"]).isSuccess)
    try XCTUnwrap(pullRequest.state).reload()
    pumpMain(until: { pullRequest.drift == .diverged(ahead: 1, behind: 0) }, "浅くなくなれば数える")
  }

  func testADriftWithoutACommonAncestorIsCounted() throws {
    XCTAssertTrue(repo.git(["switch", "-q", "--orphan", "unrelated"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-q", "--allow-empty", "-m", "unrelated"]).isSuccess)
    let unrelated = repo.head()
    XCTAssertTrue(repo.git(["switch", "-q", "-f", "main"]).isSuccess)
    let pullRequest = try watchAnOpenPullRequest(head: unrelated)
    pumpMain(
      until: { pullRequest.drift == .diverged(ahead: 2, behind: 1) },
      "手元の 2 つと PR の 1 つ")
  }

  private func commit(_ revision: String) throws -> String {
    let output = repo.git(["rev-parse", revision])
    XCTAssertTrue(output.isSuccess)
    return output.stdoutText.trimmingCharacters(in: .newlines)
  }
}
