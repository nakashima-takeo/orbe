import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class GitHubCacheTests: OrbeTestCase {

  func testBranchPRFetchNamesTheBranchAcrossAllStates() {
    let arguments = GitHubCLI.branchPRArguments(head: "refactor/phase2-2b")
    let pairs = zip(arguments, arguments.dropFirst())

    XCTAssertTrue(pairs.contains { $0 == ("--head", "refactor/phase2-2b") }, "ブランチを名指しする")
    XCTAssertTrue(pairs.contains { $0 == ("--state", "all") }, "閉じた PR も引く")
    XCTAssertTrue(pairs.contains { $0 == ("--limit", "100") }, "gh の上限まで引く")
    let named = GitHubCLI.branchPRArguments(
      head: "feat", repository: GitHubRepoName(nameWithOwner: "o/r"))
    XCTAssertTrue(
      zip(named, named.dropFirst()).contains { $0 == ("-R", "github.com/o/r") },
      "名指しするリポジトリはホストも付ける（GH_HOST に左右されない）")
  }

  func testBranchPRFetchRequestsEveryFieldThePullRequestIsReadFrom() throws {
    let arguments = GitHubCLI.branchPRArguments(head: "feat")
    let fields = try XCTUnwrap(arguments.firstIndex(of: "--json")) + 1
    let requested = Set(arguments[fields].split(separator: ",").map(String.init))
    let output: [String: Any] = [
      "number": 7, "headRefName": "feat", "state": "OPEN", "baseRefName": "main",
      "headRepository": ["name": "r"], "headRepositoryOwner": ["login": "o"],
      "url": "https://github.com/o/r/pull/7", "createdAt": "2026-01-01T00:00:00Z",
    ]

    let pr = try JSONDecoder().decode(
      GitHubBranchPR.self,
      from: JSONSerialization.data(withJSONObject: output.filter { requested.contains($0.key) }))

    XCTAssertEqual(
      pr.head, GitHubBranchRef(repo: GitHubRepoName(nameWithOwner: "o/r"), branch: "feat"))
    XCTAssertEqual(pr.url, "https://github.com/o/r/pull/7")
    XCTAssertEqual(pr.createdAt, "2026-01-01T00:00:00Z", "fork と親の PR を並べる作成日時")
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
