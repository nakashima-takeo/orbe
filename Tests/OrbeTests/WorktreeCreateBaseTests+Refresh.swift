import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
extension WorktreeCreateBaseTests {

  func testStaleLocalBranchIsReportedAfterTheFetchLands() throws {
    let provider = try startWithSlowFetch()
    guard
      case .staleBranch(let sync, let relativeDate) = try prepareReleasingTheFetch(
        provider, .localBranch(name: "stale"))
    else {
      return XCTFail("着地後の値で遅れを返す")
    }
    XCTAssertEqual(sync.name, "stale")
    XCTAssertEqual(sync.upstream.short, "origin/stale")
    XCTAssertEqual(sync.ahead, 0)
    XCTAssertEqual(sync.behind, 1)
    XCTAssertFalse(relativeDate.isEmpty, "最新化の画面が「そのまま作成」に出すブランチの相対日時")
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: dir.appendingPathComponent("wt-stale").path),
      "問うだけで作らない")
  }

  func testDivergedLocalBranchIsCreatedAsIs() throws {
    let localTip = advanceLocally("stale")
    let provider = try start()
    XCTAssertTrue(waitUntil(20) { provider.facts.remoteFetchLanded }, "前提: 着地している")
    let path = try resolve(provider, .localBranch(name: "stale"))
    XCTAssertEqual(head(of: path), localTip)
  }

  func testRefreshAndCreateFastForwardsThenCreates() throws {
    let provider = try start()
    let sync = try staleSync(provider)
    var creatingCalls = 0
    var result: Result<WorktreeRepoFacts.DirectoryResolution, GitRefreshFailure>?
    provider.facts.refreshAndCreate(
      sync, creating: { creatingCalls += 1 }, completion: { result = $0 })
    XCTAssertTrue(waitUntil(30) { result != nil })
    guard case .success(.ready(let path)) = try XCTUnwrap(result) else {
      return XCTFail("\(String(describing: result))")
    }
    XCTAssertEqual(creatingCalls, 1)
    XCTAssertEqual(head(of: path), originTip("stale"))
    XCTAssertEqual(oid(["rev-parse", "stale"], cwd: local), originTip("stale"), "ローカル ref が進む")
    XCTAssertNil(palette.items.first { $0.label == "stale" }?.sync, "引き直しでピルが消える")
  }

  func testOccupiedDestinationStopsTheRefreshPromptAndFastForward() throws {
    let provider = try start()
    let sync = try staleSync(provider)
    let before = oid(["rev-parse", "refs/heads/stale"], cwd: local)
    XCTAssertNotEqual(before, originTip("stale"))
    let parent = (provider.facts.worktreeBase as NSString).deletingLastPathComponent
    let path = parent + "/wt-stale"
    XCTAssertTrue(run(["worktree", "add", "-q", path, "mine"], cwd: local).isSuccess)
    let expected = GitFailure.worktreePathOccupied(path: path, branch: "mine")
      .text(provider.localization)

    let outcome = try prepare(provider, .localBranch(name: "stale"))
    guard case .resolved(.failed(let message)) = outcome else {
      return XCTFail("作成先の衝突時に最新化の確認画面へ遷移しました")
    }
    XCTAssertEqual(message, expected)
    var result: Result<WorktreeRepoFacts.DirectoryResolution, GitRefreshFailure>?
    provider.facts.refreshAndCreate(
      sync, creating: { XCTFail("作成先の衝突時に作成を開始しました") }, completion: { result = $0 })
    XCTAssertTrue(waitUntil(20) { result != nil })
    guard case .success(.failed(let failure)) = try XCTUnwrap(result) else {
      return XCTFail("最新化時に作成先の衝突を検出できませんでした")
    }
    XCTAssertEqual(failure, expected)
    XCTAssertEqual(oid(["rev-parse", "refs/heads/stale"], cwd: local), before)
  }

  func testRefreshRefusesWhenTheUpstreamDiverged() throws {
    let provider = try start()
    let sync = try staleSync(provider)
    let other = dir.appendingPathComponent("other").path
    XCTAssertTrue(run(["checkout", "-q", "stale"], cwd: other).isSuccess)
    XCTAssertTrue(run(["reset", "-q", "--hard", "main"], cwd: other).isSuccess)
    XCTAssertTrue(run(["commit", "-q", "--allow-empty", "-m", "rewritten"], cwd: other).isSuccess)
    XCTAssertTrue(run(["push", "-q", "-f", "origin", "stale"], cwd: other).isSuccess)
    let before = oid(["rev-parse", "stale"], cwd: local)

    var result: Result<WorktreeRepoFacts.DirectoryResolution, GitRefreshFailure>?
    provider.facts.refreshAndCreate(
      sync, creating: { XCTFail("作成に進まない") }, completion: { result = $0 })
    XCTAssertTrue(waitUntil(30) { result != nil })
    guard case .failure(.fastForward(nil)) = try XCTUnwrap(result) else {
      return XCTFail("\(String(describing: result))")
    }
    XCTAssertEqual(oid(["rev-parse", "stale"], cwd: local), before, "ローカル ref は無傷")
  }

  func testRefreshRefusesABranchCheckedOutMeanwhile() throws {
    let provider = try start()
    let sync = try staleSync(provider)
    let elsewhere = dir.appendingPathComponent("elsewhere").path
    XCTAssertTrue(run(["worktree", "add", "-q", elsewhere, "stale"], cwd: local).isSuccess)
    let before = oid(["rev-parse", "stale"], cwd: local)

    var result: Result<WorktreeRepoFacts.DirectoryResolution, GitRefreshFailure>?
    provider.facts.refreshAndCreate(sync, creating: {}, completion: { result = $0 })
    XCTAssertTrue(waitUntil(30) { result != nil })
    guard case .failure(.fastForward(.some(.reason(let reason)))) = try XCTUnwrap(result) else {
      return XCTFail("\(String(describing: result))")
    }
    XCTAssertTrue(reason.contains("checked out"), reason)
    XCTAssertEqual(oid(["rev-parse", "stale"], cwd: local), before)
  }

  func testCreateAsIsStartsFromTheLocalTipAndLeavesTheRefAlone() throws {
    let provider = try start()
    let sync = try staleSync(provider)
    let before = oid(["rev-parse", "stale"], cwd: local)
    XCTAssertNotEqual(before, originTip("stale"), "前提: 遅れている")

    var resolution: WorktreeRepoFacts.DirectoryResolution?
    provider.facts.createLocalBranchWorktree(name: sync.name) { resolution = $0 }
    XCTAssertTrue(waitUntil(30) { resolution != nil })
    guard case .ready(let path) = try XCTUnwrap(resolution) else {
      return XCTFail("\(String(describing: resolution))")
    }
    XCTAssertEqual(head(of: path), before, "遅れたまま手元の地点から作る")
    XCTAssertEqual(oid(["rev-parse", "stale"], cwd: local), before, "ローカル ref は動かない")
  }

  func testRefreshReportsFetchFailure() throws {
    let provider = try start()
    let sync = try staleSync(provider)
    XCTAssertTrue(
      run(["remote", "set-url", "origin", dir.appendingPathComponent("gone.git").path], cwd: local)
        .isSuccess)
    var result: Result<WorktreeRepoFacts.DirectoryResolution, GitRefreshFailure>?
    provider.facts.refreshAndCreate(sync, creating: {}, completion: { result = $0 })
    XCTAssertTrue(waitUntil(30) { result != nil })
    guard case .failure(.fetch(.reason(let reason))) = try XCTUnwrap(result) else {
      return XCTFail("\(String(describing: result))")
    }
    XCTAssertTrue(reason.contains("fatal:"), reason)
  }

  func staleSync(_ provider: WorktreePaletteDataProvider) throws
    -> WorktreeBranchSync
  {
    XCTAssertTrue(waitUntil(20) { provider.facts.remoteFetchLanded }, "前提: 着地している")
    let sync = try XCTUnwrap(palette.items.first { $0.label == "stale" }?.sync)
    XCTAssertTrue(sync.isFastForwardable)
    return sync
  }

  private func advanceLocally(_ branch: String) -> String {
    let tree = oid(["rev-parse", "\(branch)^{tree}"], cwd: local)
    let commit = oid(["commit-tree", tree, "-p", branch, "-m", "local"], cwd: local)
    XCTAssertTrue(run(["update-ref", "refs/heads/\(branch)", commit], cwd: local).isSuccess)
    return commit
  }
}
