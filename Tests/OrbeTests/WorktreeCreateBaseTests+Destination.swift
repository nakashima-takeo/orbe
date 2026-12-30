import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
extension WorktreeCreateBaseTests {
  func testListingFailureStopsThePromptRefreshRemoteFetchAndAdd() throws {
    XCTAssertTrue(run(["remote", "add", "upstream", origin], cwd: local).isSuccess)
    let provider = try start()
    let sync = try staleSync(provider)
    let repo = try XCTUnwrap(provider.facts.repo)
    let expected = try preventListing(in: repo)
    XCTAssertEqual(try gitResult { repo.worktrees(completion: $0) }, [])
    TestEnvironment.set(["GIT_TRACE": tracePath])

    let destinations: [WorktreeDestination] = [
      .localBranch(name: "stale"), .localBranch(name: "mine"),
      .remoteBranch(GitRemoteBranchRef(remote: "upstream", branch: "feat"), existingWorktree: nil),
    ]
    for destination in destinations {
      guard case .resolved(.failed(let message)) = try prepare(provider, destination) else {
        return XCTFail("登録一覧の取得失敗時に作成処理が継続しました")
      }
      XCTAssertEqual(message, expected)
    }
    let result = try gitResult {
      provider.facts.refreshAndCreate(
        sync, creating: { XCTFail("作成処理が開始されました") }, completion: $0)
    }
    guard case .success(.failed(let message)) = result else {
      return XCTFail("登録一覧の取得失敗時に最新化処理が継続しました")
    }
    XCTAssertEqual(message, expected)
    let commands = try String(contentsOfFile: tracePath, encoding: .utf8)
    XCTAssertTrue(commands.contains("worktree list"))
    for command in ["git fetch ", "merge-base --is-ancestor", "worktree add", "check-ignore"] {
      XCTAssertFalse(commands.contains(command), commands)
    }
  }

  func testRegistrationDuringFetchPreventsLocalRefUpdate() throws {
    try checkDestinationDuringRefresh { repo, path in
      let failure = try gitResult {
        repo.addWorktree(
          path: path, base: "mine", newBranch: nil, mainWorktree: repo.mainWorktree, completion: $0)
      }
      XCTAssertNil(failure)
      return GitFailure.worktreePathOccupied(path: path, branch: "mine")
        .text(LocalizationStore(language: .ja))
    }
  }

  func testListingFailureAfterFetchPreventsLocalRefUpdate() throws {
    try checkDestinationDuringRefresh { repo, _ in try self.preventListing(in: repo) }
  }

  private var tracePath: String { dir.appendingPathComponent("commands").path }

  private func preventListing(in repo: GitRepo) throws -> String {
    let linked = repo.root + "-locked"
    XCTAssertTrue(run(["worktree", "add", "-q", "--detach", linked], cwd: local).isSuccess)
    let gitDir = try XCTUnwrap(GitWorktreeOperationProbe.gitDir(worktreeAt: linked))
    try FileManager.default.createDirectory(
      atPath: gitDir + "/locked", withIntermediateDirectories: false)
    let output = run(["worktree", "list"] + WorktreeParser.listOptions, cwd: local)
    XCTAssertFalse(output.isSuccess)
    let message = GitRepo.failureReason(of: output)
    XCTAssertFalse(message.isEmpty)
    return message
  }

  private func checkDestinationDuringRefresh(
    _ change: (GitRepo, String) throws -> String
  ) throws {
    let provider = try start()
    let sync = try staleSync(provider)
    let repo = try XCTUnwrap(provider.facts.repo)
    let path = (provider.facts.worktreeBase as NSString).deletingLastPathComponent + "/wt-stale"
    let before = oid(["rev-parse", "refs/heads/stale"], cwd: local)
    XCTAssertNotEqual(before, originTip("stale"))
    let gate = try GitHangFixture()
    let wrapper = try gate.installScript(
      "upload-pack", body: gate.waitingBody + "\nexec git-upload-pack \"$@\"")
    XCTAssertTrue(run(["config", "remote.origin.uploadpack", wrapper], cwd: local).isSuccess)
    defer { gate.release() }
    var result: Result<WorktreeRepoFacts.DirectoryResolution, GitRefreshFailure>?
    provider.facts.refreshAndCreate(
      sync, creating: { XCTFail("ローカル参照の更新前に中止する必要があります") },
      completion: { result = $0 })
    XCTAssertTrue(gate.pumpUntilHung())
    let expected = try change(repo, path)
    TestEnvironment.set(["GIT_TRACE": tracePath])
    gate.release()
    XCTAssertTrue(waitUntil(20) { result != nil })
    guard case .success(.failed(let message)) = try XCTUnwrap(result) else {
      return XCTFail("最新化中の作成先の変更を検出できませんでした")
    }
    XCTAssertEqual(message, expected)
    XCTAssertEqual(oid(["rev-parse", "refs/heads/stale"], cwd: local), before)
    let commands = try String(contentsOfFile: tracePath, encoding: .utf8)
    let ancestry = try XCTUnwrap(commands.range(of: "merge-base --is-ancestor"))
    let listing = try XCTUnwrap(commands.range(of: "worktree list"))
    XCTAssertLessThan(ancestry.lowerBound, listing.lowerBound)
    XCTAssertFalse(commands.contains("git fetch "))
    XCTAssertFalse(commands.contains("worktree add"))
  }
}
