import XCTest

@testable import Orbe

extension WorktreeCreateBaseTests {
  private func addUpstream(url: String? = nil) {
    XCTAssertTrue(run(["remote", "add", "upstream", url ?? origin], cwd: local).isSuccess)
  }

  private func advance(_ branch: String) -> String {
    let next = oid(
      [
        "-c", "user.name=t", "-c", "user.email=t@example.com", "commit-tree",
        "\(branch)^{tree}", "-p", branch, "-m", "next",
      ], cwd: origin)
    XCTAssertTrue(run(["update-ref", "refs/heads/\(branch)", next], cwd: origin).isSuccess)
    return next
  }

  func testABranchOfAnotherRemoteIsFetchedRightBeforeCreatingFromIt() throws {
    addUpstream()
    let provider = try start()
    XCTAssertFalse(
      run(["rev-parse", "--verify", "-q", "refs/remotes/upstream/feat"], cwd: local).isSuccess,
      "前提: まだ fetch していない")

    let remote = try resolve(provider, .remoteBranch(name: "upstream/feat", existingWorktree: nil))
    XCTAssertEqual(head(of: remote), originTip("feat"), "リモートブランチから作る")
    let next = advance("feat")
    let created = try resolve(provider, .newBranch(name: "issue/50", base: .ref("upstream/feat")))
    XCTAssertEqual(head(of: created), next, "origin 以外の remote のブランチをベースに新しいブランチを作る")
  }

  func testAStaleRefOfAnotherRemoteIsRefreshedBeforeCreating() throws {
    addUpstream()
    XCTAssertTrue(run(["fetch", "-q", "upstream"], cwd: local).isSuccess)
    let tip = advance("feat")
    XCTAssertNotEqual(oid(["rev-parse", "upstream/feat"], cwd: local), tip, "前提: 手元の ref は古い")
    let provider = try start()

    let path = try resolve(provider, .remoteBranch(name: "upstream/feat", existingWorktree: nil))

    XCTAssertEqual(head(of: path), tip, "その remote の今の先頭から作る")
  }

  func testCreationFromAnotherRemoteContinuesWithTheLocalRefWhenItsFetchFails() throws {
    addUpstream(url: dir.appendingPathComponent("gone.git").path)
    let known = oid(["rev-parse", "origin/feat"], cwd: local)
    XCTAssertTrue(run(["update-ref", "refs/remotes/upstream/feat", known], cwd: local).isSuccess)
    let provider = try start()

    let path = try resolve(provider, .remoteBranch(name: "upstream/feat", existingWorktree: nil))

    XCTAssertEqual(head(of: path), known, "手元の upstream/feat から続行")
  }

  func testCreationFromAnotherRemoteWithoutALocalRefFailsWithTheFetchReason() throws {
    addUpstream(url: dir.appendingPathComponent("gone.git").path)
    let provider = try start()

    let outcome = try prepare(provider, .remoteBranch(name: "upstream/feat", existingWorktree: nil))

    guard case .resolved(.failed(let message)) = outcome else {
      return XCTFail("作れない: \(outcome)")
    }
    XCTAssertTrue(message.contains("gone.git"), "fetch の失敗の理由: \(message)")
  }

  func testABranchOutsideTheFetchSettingsOfItsRemoteFailsWithoutLeavingARef() throws {
    XCTAssertTrue(run(["remote", "add", "-t", "main", "upstream", origin], cwd: local).isSuccess)
    let provider = try start()

    let outcome = try prepare(provider, .remoteBranch(name: "upstream/feat", existingWorktree: nil))

    guard case .resolved(.failed(let message)) = outcome else {
      return XCTFail("作れない: \(outcome)")
    }
    XCTAssertEqual(
      message,
      LocalizationStore(language: .ja).format(
        .worktreePaletteErrFetchExcludesBranch, "upstream", "feat"))
    for ref in ["refs/remotes/upstream/feat", "refs/heads/feat"] {
      XCTAssertFalse(exists(ref), "\(ref) を残さない")
    }
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: dir.appendingPathComponent("wt-feat").path))
  }

  func testALocalBranchNamedLikeARemoteBranchIsUsedAsItIs() throws {
    addUpstream()
    XCTAssertTrue(run(["fetch", "-q", "upstream"], cwd: local).isSuccess)
    let fetched = oid(["rev-parse", "refs/remotes/upstream/feat"], cwd: local)
    _ = advance("feat")
    XCTAssertTrue(run(["branch", "upstream/feat", "stale"], cwd: local).isSuccess)
    let provider = try start()

    let created = try resolve(provider, .newBranch(name: "issue/60", base: .ref("upstream/feat")))

    XCTAssertEqual(head(of: created), oid(["rev-parse", "stale"], cwd: local), "ローカルブランチから作る")
    XCTAssertTrue(exists("refs/heads/issue/60"), "指定した名前のブランチを作る")
    XCTAssertEqual(
      oid(["rev-parse", "refs/remotes/upstream/feat"], cwd: local), fetched,
      "remote のブランチを fetch しない")
  }

  func testARemoteBranchIsOpenedEvenWithALocalBranchOfTheSameName() throws {
    addUpstream()
    XCTAssertTrue(run(["branch", "upstream/feat", "main"], cwd: local).isSuccess)
    let provider = try start()

    let path = try resolve(provider, .remoteBranch(name: "upstream/feat", existingWorktree: nil))

    XCTAssertEqual(head(of: path), originTip("feat"), "remote のブランチから作る")
    XCTAssertEqual(oid(["config", "--get", "branch.feat.remote"], cwd: local), "upstream")
    XCTAssertEqual(oid(["config", "--get", "branch.feat.merge"], cwd: local), "refs/heads/feat")
  }

  private func exists(_ ref: String) -> Bool {
    run(["rev-parse", "--verify", "-q", ref], cwd: local).isSuccess
  }
}
