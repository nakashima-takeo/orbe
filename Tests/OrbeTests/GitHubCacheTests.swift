import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class GitHubCacheTests: OrbeTestCase {

  func testBranchPRFetchUsesThePushOwnerAndBranchForBothRepositories() {
    let head = GitHubBranchRef(
      repo: GitHubRepoName(nameWithOwner: "me/r"), branch: "refactor/phase2-2b")
    let order = ["-f", "sort=created", "-f", "direction=desc", "-f", "per_page=100"]
    XCTAssertEqual(
      GitHubCLI.branchPRArguments(head: head, repository: head.repo, state: .all),
      [
        "api", "--hostname", "github.com", "-X", "GET", "repos/me/r/pulls",
        "-f", "head=me:refactor/phase2-2b", "-f", "state=all",
      ] + order)
    XCTAssertEqual(
      GitHubCLI.branchPRArguments(
        head: head, repository: GitHubRepoName(nameWithOwner: "up/r"), state: .open),
      [
        "api", "--hostname", "github.com", "-X", "GET", "repos/up/r/pulls",
        "-f", "head=me:refactor/phase2-2b", "-f", "state=open",
      ] + order)
  }

  func testBranchCacheRejectsOlderWritesAndRemovalsAfterApplyingANewerResult() {
    let cache = GitHubCache()
    let head = GitHubBranchRef(repo: GitHubRepoName(nameWithOwner: "me/r"), branch: "feat")
    let first = cache.beginBranchPullRequestsFetch(head: head, for: "repo")
    let second = cache.beginBranchPullRequestsFetch(head: head, for: "repo")
    XCTAssertLessThan(first, second)

    cache.setBranchPullRequests([], head: head, for: "repo", generation: first)
    XCTAssertEqual(cache.entry(for: "repo")?.branchPullRequests[head], [])
    cache.removeBranchPullRequests(head: head, for: "repo", generation: second)
    cache.setBranchPullRequests([], head: head, for: "repo", generation: first)
    XCTAssertNil(cache.entry(for: "repo")?.branchPullRequests[head])

    let third = cache.beginBranchPullRequestsFetch(head: head, for: "repo")
    XCTAssertLessThan(second, third)
    cache.setBranchPullRequests([], head: head, for: "repo", generation: third)
    cache.removeBranchPullRequests(head: head, for: "repo", generation: second)
    XCTAssertEqual(cache.entry(for: "repo")?.branchPullRequests[head], [])
  }

  func testBranchCacheGenerationsAreIndependentPerRepositoryAndHead() {
    let cache = GitHubCache()
    let repo = GitHubRepoName(nameWithOwner: "me/r")
    let head = GitHubBranchRef(repo: repo, branch: "feat")
    let other = GitHubBranchRef(repo: repo, branch: "other")
    let otherHead = cache.beginBranchPullRequestsFetch(head: other, for: "repo")
    let otherRepo = cache.beginBranchPullRequestsFetch(head: head, for: "other")
    _ = cache.beginBranchPullRequestsFetch(head: head, for: "repo")
    let latest = cache.beginBranchPullRequestsFetch(head: head, for: "repo")
    cache.removeBranchPullRequests(head: head, for: "repo", generation: latest)

    cache.setBranchPullRequests([], head: other, for: "repo", generation: otherHead)
    cache.setBranchPullRequests([], head: head, for: "other", generation: otherRepo)

    XCTAssertEqual(cache.entry(for: "repo")?.branchPullRequests, [other: []])
    XCTAssertEqual(cache.entry(for: "other")?.branchPullRequests, [head: []])
  }

  func testBranchPRDecodesTheHeadAndWebURL() throws {
    let output = """
      [{"number":7,"state":"open","base":{"ref":"main"},
        "head":{"ref":"feat","repo":{"name":"r","owner":{"login":"o"}}},
        "url":"https://api.github.com/repos/o/r/pulls/7",
        "html_url":"https://github.com/o/r/pull/7","created_at":"2026-01-01T00:00:00Z"}]
      """
    let pr = try XCTUnwrap(GitHubCLI.decodeBranchPullRequests(from: Data(output.utf8))?.first)
    XCTAssertEqual(
      pr.head, GitHubBranchRef(repo: GitHubRepoName(nameWithOwner: "o/r"), branch: "feat"))
    XCTAssertEqual(pr.number, 7)
    XCTAssertEqual(pr.state, "OPEN")
    XCTAssertEqual(pr.baseRefName, "main")
    XCTAssertEqual(pr.url, "https://github.com/o/r/pull/7")
    XCTAssertEqual(pr.createdAt, "2026-01-01T00:00:00Z")
  }

  func testBranchPRDecodingDistinguishesMergesAndRejectsUnknownStates() {
    func decode(_ state: String) -> [GitHubBranchPR]? {
      let output = """
        [{"number":8,"state":"closed","merged_at":"2026-01-02T00:00:00Z",
          "base":{"ref":"main"},"head":{"ref":"feat","repo":null}},
         {"number":7,"state":"\(state)","merged_at":null,
          "base":{"ref":"main"},"head":{"ref":"feat","repo":null}}]
        """
      return GitHubCLI.decodeBranchPullRequests(from: Data(output.utf8))
    }

    XCTAssertEqual(decode("closed")?.map(\.state), ["MERGED", "CLOSED"])
    XCTAssertNil(decode("unknown"))
  }

  func testWorktreeBranchesTargetNonMainWorktreeBranchesOnly() {
    let heads = WorktreePaletteDataProvider.worktreeBranches(of: [
      GitWorktree(path: "/repo", branch: "main", head: "a", isMain: true),
      GitWorktree(path: "/wt/x", branch: "refactor/phase2-2b", head: "b", isMain: false),
      GitWorktree(path: "/wt/detached", branch: nil, head: "c", isMain: false),
    ])
    XCTAssertEqual(heads, ["refactor/phase2-2b"])
  }

  func testAuthProbeIsReadyOfflineWithGitHubDotComCredentials() throws {
    let dir = TestScratch.caseDir
      .appendingPathComponent("orbe-gh-probe-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let script = """
      #!/bin/sh
      [ "$1 $2" = "auth token" ] || exit 1
      case " $* " in *" --hostname github.com "*) exit 0 ;; esac
      exit 1
      """
    let gh = dir.appendingPathComponent("gh").path
    try script.write(toFile: gh, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: gh)
    let path = dir.path
    ShellPATH.shared = ShellPATH(probe: { path })

    var availability: GitHubAvailability?
    let done = expectation(description: "probe")
    GitHubCLI().probe(cwd: dir.path, isGitHub: true) {
      availability = $0
      done.fulfill()
    }
    wait(for: [done], timeout: 30)

    XCTAssertEqual(availability, .ready)
  }
}
