import CryptoKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ▾ メニュー保持中の先行部分操作失敗に対するスナップショット捕捉、および先行 `unknown` 残存・
/// index 不変時の `unstagePartial` 失敗に対する行反映前コミット拒否の回帰テスト。
extension ScmOwnWritesTests {
  /// 部分ステージ実行中に取得した写し（▾ メニュー表示中に相当）は、表示中に外部変更で先行操作が
  /// 失敗完了し行が最新へ追いついた後でも、`amend`・`commitAndPush` を `.contentMismatch` で拒否する。
  func testMenuSnapshotCapturedDuringInFlightPartialStageRefusesAfterExternalFailure() throws {
    try verifyMenuSnapshotAfterInFlightPartialStage(kind: .amend, addingOrigin: false) {
      $0.amend()
    }
    try verifyMenuSnapshotAfterInFlightPartialStage(kind: .commitAndPush, addingOrigin: true) {
      $0.commitAndPush()
    }
  }

  private func verifyMenuSnapshotAfterInFlightPartialStage(
    kind: SourceControl.Kind, addingOrigin: Bool, act: (ScmCommitSnapshot) -> Void
  ) throws {
    let slow = try makeSlowFixture(scriptName: "clean-menu-\(kind).sh")
    let (fixture, root, clean) = (slow.fixture, slow.root, slow.clean)
    defer { fixture.release() }
    let bare = addingOrigin ? try addBareOrigin(to: fixture) : nil
    let originHeadBefore = bare.map {
      GitRunner.shared.runSync(["rev-parse", "HEAD"], cwd: $0).stdoutText
    }
    let origOid = trimmed(fixture.git(["rev-parse", ":x.slow"]))
    let worktreeBytes = Data("A\nB\n".utf8)
    try worktreeBytes.write(to: URL(fileURLWithPath: root + "/x.slow"))

    let panel = ScmPanel(root: root)
    panel.isLive = true
    panel.isShown = true
    defer {
      panel.isShown = false
      panel.isLive = false
    }
    pumpMain(until: { panel.changes.changes.map(\.path) == ["x.slow"] }, "\(kind): 変更検知")
    XCTAssertTrue(fixture.git(["config", "filter.slow.clean", clean]).isSuccess)

    panel.stagePartial(
      GitPartialStage(
        path: "x.slow", expectedIndex: .blob(oid: origOid),
        expectedWorktree: .digest(Data(SHA256.hash(data: worktreeBytes))),
        selection: .init(oldLines: [0], newLines: [0])))
    XCTAssertTrue(fixture.pumpUntilHung(), "\(kind): 前提: clean filter 停止中")

    panel.control.message = "menu-snapshot-\(kind)"
    let menuSnapshot = panel.commitSnapshot()

    let extOid = trimmed(
      GitRunner.shared.runSync(
        ["hash-object", "-w", "--stdin"], cwd: root, stdin: Data("SECRET_MENU\n".utf8)))
    XCTAssertTrue(
      fixture.git(["update-index", "--cacheinfo", "100644,\(extOid),x.slow"]).isSuccess)
    let headBefore = trimmed(fixture.git(["rev-parse", "HEAD"]))
    fixture.release()
    pumpMain(
      until: { panel.control.operations.isEmpty && panel.changes.staged.map(\.path) == ["x.slow"] },
      timeout: 20, "\(kind): 先行失敗完了と行反映")
    XCTAssertFalse(panel.ownWrites.hasFailedPartialIndexWrite)
    XCTAssertTrue(panel.ownWrites.pendingPartialTokens.isEmpty)

    act(menuSnapshot)
    pumpMain(until: { panel.control.operations.isEmpty }, timeout: 20, "\(kind): メニュー実行")
    XCTAssertEqual(panel.control.failure, .init(kind: kind, cause: .git(.contentMismatch)))
    XCTAssertEqual(trimmed(fixture.git(["rev-parse", "HEAD"])), headBefore)
    XCTAssertEqual(trimmed(fixture.git(["rev-parse", ":x.slow"])), extOid)
    if let bare {
      XCTAssertEqual(
        GitRunner.shared.runSync(["rev-parse", "HEAD"], cwd: bare).stdoutText, originHeadBefore)
    }
  }

  /// 部分解除実行中に取得した写し（▾ メニュー表示中）も、先行部分解除の外部変更による失敗完了後に
  /// `amend` を `.contentMismatch` で拒否し外部変更をコミットしない。
  func testMenuSnapshotCapturedDuringInFlightPartialUnstageRefusesAfterExternalFailure() throws {
    let slow = try makeSlowFixture(scriptName: "clean-menu-unstage.sh")
    let (fixture, root, clean) = (slow.fixture, slow.root, slow.clean)
    defer { fixture.release() }
    let headOid = trimmed(fixture.git(["rev-parse", "HEAD:x.slow"]))
    try Data("A\nB\n".utf8).write(to: URL(fileURLWithPath: root + "/x.slow"))
    XCTAssertTrue(fixture.git(["add", "x.slow"]).isSuccess)
    let stagedOid = trimmed(fixture.git(["rev-parse", ":x.slow"]))

    let panel = ScmPanel(root: root)
    panel.isLive = true
    panel.isShown = true
    defer {
      panel.isShown = false
      panel.isLive = false
    }
    pumpMain(until: { panel.changes.staged.map(\.path) == ["x.slow"] }, "staged 検知")
    XCTAssertTrue(fixture.git(["config", "filter.slow.clean", clean]).isSuccess)

    panel.unstagePartial(
      GitPartialUnstage(
        path: "x.slow", originalPath: nil, expectedHead: .blob(oid: headOid),
        expectedIndex: .blob(oid: stagedOid), selection: .init(oldLines: [0], newLines: [0])))
    XCTAssertTrue(fixture.pumpUntilHung(), "前提: clean filter 停止中")

    panel.control.message = "menu-snapshot-unstage"
    let menuSnapshot = panel.commitSnapshot()

    let extOid = GitRunner.shared.runSync(
      ["hash-object", "-w", "--stdin"], cwd: root, stdin: Data("SECRET_UNSTAGE_MENU\n".utf8)
    ).stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
    XCTAssertTrue(
      fixture.git(["update-index", "--cacheinfo", "100644,\(extOid),x.slow"]).isSuccess)
    let headBefore = fixture.git(["rev-parse", "HEAD"]).stdoutText
      .trimmingCharacters(in: .whitespacesAndNewlines)
    fixture.release()
    pumpMain(
      until: { panel.control.operations.isEmpty && !panel.changesArePending }, timeout: 20,
      "先行部分解除の失敗完了")

    menuSnapshot.amend()
    pumpMain(until: { panel.control.operations.isEmpty }, timeout: 20, "メニュー amend")
    XCTAssertEqual(panel.control.failure, .init(kind: .amend, cause: .git(.contentMismatch)))
    XCTAssertEqual(
      fixture.git(["rev-parse", "HEAD"]).stdoutText.trimmingCharacters(in: .whitespacesAndNewlines),
      headBefore)
    XCTAssertEqual(
      fixture.git(["rev-parse", ":x.slow"]).stdoutText.trimmingCharacters(
        in: .whitespacesAndNewlines),
      extOid)
  }

  /// 先行する自分の書き込みで `unknown` が残る状態での `unstagePartial` 失敗、および index OID 不変で
  /// `unstagePartial` が失敗した直後（行反映前）のコミットは、いずれも `.contentMismatch` で拒否される。
  func testFailedPartialUnstageBeforeRowRebuildRefusesWithPriorUnknownAndUnchangedIndex() throws {
    try verifyPriorUnknownThenFailedPartialUnstage()
    try verifyUnchangedIndexFailedPartialUnstage()
  }

  private func verifyPriorUnknownThenFailedPartialUnstage() throws {
    let repo = try TempGitRepo()
    try repo.write("a.txt", "1\n2\n")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "init"]).isSuccess)
    try repo.write("a.txt", "1\nOWN\n")

    let panel = ScmPanel(root: repo.root)
    panel.isLive = true
    panel.isShown = true
    defer {
      panel.isShown = false
      panel.isLive = false
    }
    pumpMain(until: { panel.changes.changes.map(\.path) == ["a.txt"] }, "変更検知")
    let headOid = repo.git(["rev-parse", "HEAD:a.txt"]).stdoutText
      .trimmingCharacters(in: .whitespacesAndNewlines)

    // 行を隠したまま自分の stage を通して unknown へ入れ、続けて外部 git add で unstagePartial を失敗させる。
    panel.isShown = false
    panel.stage(panel.changes.changes.map(\.row))
    pumpMain(until: { panel.control.operations.isEmpty }, timeout: 20, "先行 stage 完了")
    try repo.write("a.txt", "1\nSECRET_AFTER_OWN_STAGE\n")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    let headBefore = repo.head()

    panel.unstagePartial(
      GitPartialUnstage(
        path: "a.txt", originalPath: nil, expectedHead: .blob(oid: headOid),
        expectedIndex: .blob(oid: headOid), selection: .init(oldLines: [1], newLines: [1])))
    pumpMain(until: { panel.control.operations.isEmpty }, timeout: 20, "unstagePartial 失敗")
    XCTAssertEqual(panel.control.failure?.cause, .git(.contentMismatch))
    XCTAssertTrue(
      panel.ownWrites.content(panel.changes).unknown.contains("a.txt"),
      "前提: 先行 stage 由来の unknown が残存している")
    XCTAssertTrue(panel.ownWrites.hasFailedPartialIndexWrite)

    panel.isShown = true
    panel.control.message = "must-not-commit-secret"
    panel.commitSnapshot().commit()
    pumpMain(until: { panel.control.operations.isEmpty }, timeout: 20, "失敗後 commit")
    XCTAssertEqual(panel.control.failure, .init(kind: .commit, cause: .git(.contentMismatch)))
    XCTAssertEqual(repo.head(), headBefore)
  }

  private func verifyUnchangedIndexFailedPartialUnstage() throws {
    let repo = try TempGitRepo()
    try repo.write("a.txt", "1\n2\n")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "init"]).isSuccess)
    try repo.write("a.txt", "1\nSTAGED\n")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)

    let panel = ScmPanel(root: repo.root)
    panel.isLive = true
    panel.isShown = true
    defer {
      panel.isShown = false
      panel.isLive = false
    }
    pumpMain(until: { panel.changes.staged.map(\.path) == ["a.txt"] }, "staged 検知")
    let stagedOid = repo.git(["rev-parse", ":a.txt"]).stdoutText
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let headBefore = repo.head()

    // index OID 不変のまま unstagePartial を失敗（expectedHead 不一致）させ、行反映前にコミットする。
    panel.unstagePartial(
      GitPartialUnstage(
        path: "a.txt", originalPath: nil,
        expectedHead: .blob(oid: "0000000000000000000000000000000000000000"),
        expectedIndex: .blob(oid: stagedOid), selection: .init(oldLines: [1], newLines: [1])))
    panel.isLive = false
    pumpMain(until: { panel.control.operations.isEmpty }, timeout: 20, "unstagePartial 失敗")
    XCTAssertEqual(panel.control.failure?.cause, .git(.contentMismatch))

    panel.isLive = true
    XCTAssertTrue(panel.ownWrites.hasFailedPartialIndexWrite)
    panel.control.message = "must-not-commit-unstaged-target"
    panel.commitSnapshot().commit()
    pumpMain(until: { panel.control.operations.isEmpty }, timeout: 20, "失敗後 commit")
    XCTAssertEqual(panel.control.failure, .init(kind: .commit, cause: .git(.contentMismatch)))
    XCTAssertEqual(repo.head(), headBefore)
  }

  private struct SlowFixture {
    let fixture: GitHangFixture
    let root: String
    let clean: String
  }

  private func makeSlowFixture(scriptName: String) throws -> SlowFixture {
    let fixture = try GitHangFixture()
    let clean = try fixture.installScript(scriptName, body: fixture.waitingBody + "\ncat")
    let root = GitWorktreeRoot.normalizedPath(fixture.root)
    try Data("*.slow filter=slow\n".utf8).write(to: URL(fileURLWithPath: root + "/.gitattributes"))
    try Data("a\nb\n".utf8).write(to: URL(fileURLWithPath: root + "/x.slow"))
    XCTAssertTrue(fixture.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(fixture.git(["commit", "-qm", "init"]).isSuccess)
    return SlowFixture(fixture: fixture, root: root, clean: clean)
  }

  private func trimmed(_ output: GitRunner.Output) -> String {
    output.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private func addBareOrigin(to fixture: GitHangFixture) throws -> String {
    let bare = TestScratch.caseDir.appendingPathComponent("origin-\(UUID().uuidString).git").path
    XCTAssertTrue(fixture.git(["init", "-q", "--bare", "-b", "main", bare]).isSuccess)
    XCTAssertTrue(fixture.git(["remote", "add", "origin", bare]).isSuccess)
    XCTAssertTrue(fixture.git(["push", "-q", "-u", "origin", "main"]).isSuccess)
    return bare
  }
}
