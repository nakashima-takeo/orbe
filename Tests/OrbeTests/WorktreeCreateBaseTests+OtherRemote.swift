import XCTest

@testable import Orbe

/// origin 以外の remote のブランチから worktree を作るときは、作成の直前にそのブランチだけを fetch すること。パレットを
/// 開いたときに裏で走る fetch は origin だけなので、ほかの remote の ref は古いか、まだ無い。
///
/// 壊れると何が起きるか: origin が自分の fork で、本体を upstream に登録したクローンで、upstream の PR のブランチから
/// 古いコードの worktree ができ、agent がその上で作業を始める。まだ fetch していなければ「ブランチが無い」で作れない。
/// fetch に失敗しただけで、手元にある ref からも作れなくなる。fetch するブランチを絞った remote では、設定の外の ref が
/// 手元に書かれ、`fetch --prune` でも消えないリモートブランチの行が一覧に残る。remote 名で始まるローカルブランチと、
/// その remote のブランチを取り違えて、作成が壊れるか、別のコミットから worktree ができる。
extension WorktreeCreateBaseTests {
  /// `upstream` を origin と同じ bare に向けて足す（fetch はしない。手元に `upstream/*` は無い）。
  private func addUpstream(url: String? = nil) {
    XCTAssertTrue(run(["remote", "add", "upstream", url ?? origin], cwd: local).isSuccess)
  }

  /// origin の bare で `branch` を 1 コミット進め、新しい先頭を返す。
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

  /// 手元に ref が無いまま fetch に失敗したら、「ブランチが無い」ではなく fetch の失敗の理由で落ちる。
  func testCreationFromAnotherRemoteWithoutALocalRefFailsWithTheFetchReason() throws {
    addUpstream(url: dir.appendingPathComponent("gone.git").path)
    let provider = try start()

    let outcome = try prepare(provider, .remoteBranch(name: "upstream/feat", existingWorktree: nil))

    guard case .resolved(.failed(let message)) = outcome else {
      return XCTFail("作れない: \(outcome)")
    }
    XCTAssertTrue(message.contains("gone.git"), "fetch の失敗の理由: \(message)")
  }

  /// fetch するブランチを絞った remote で、設定の外のブランチから作ろうとしたときは、その ref を手元に書かず、
  /// worktree もブランチも作らずに、remote の設定が原因だというエラーを返す。絞った remote は `git remote add -t main`
  /// で作られる。v2.31.0 より前の gh の `gh repo clone` も、fork の clone の upstream をこの設定にする。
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

  /// remote 名で始まるローカルブランチ（`upstream/x`）をベースに選んだら、そのローカルブランチから作る。同じ名前の
  /// remote のブランチを fetch しない（fetch すると同じ短い名前の ref が 2 つになり、git が作成を拒む）。
  func testALocalBranchNamedLikeARemoteBranchIsUsedAsItIs() throws {
    addUpstream()
    XCTAssertTrue(run(["branch", "upstream/feat", "main"], cwd: local).isSuccess)
    let provider = try start()

    let created = try resolve(provider, .newBranch(name: "issue/60", base: .ref("upstream/feat")))

    XCTAssertEqual(head(of: created), oid(["rev-parse", "main"], cwd: local), "ローカルブランチから作る")
    XCTAssertFalse(exists("refs/remotes/upstream/feat"), "remote のブランチを fetch しない")
  }

  /// 同じ名前の remote 追跡 ref（`refs/remotes/upstream/feat`）が手元にあっても、ベースに選んだ名前はローカルブランチ
  /// として渡す（短い名前のまま渡すと、git が 2 つの ref のどちらを指すのか決められず、作成に失敗する）。
  func testALocalBranchNamedLikeAFetchedRemoteBranchIsUsedAsItIs() throws {
    addUpstream()
    XCTAssertTrue(run(["fetch", "-q", "upstream"], cwd: local).isSuccess)
    XCTAssertTrue(run(["branch", "upstream/feat", "main"], cwd: local).isSuccess)
    let provider = try start()

    let created = try resolve(provider, .newBranch(name: "issue/61", base: .ref("upstream/feat")))

    XCTAssertEqual(head(of: created), oid(["rev-parse", "main"], cwd: local), "ローカルブランチから作る")
  }

  /// リモートブランチの行は、同じ名前のローカルブランチ（`upstream/feat`）があっても、その remote のブランチから作り、
  /// それを追跡する。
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
