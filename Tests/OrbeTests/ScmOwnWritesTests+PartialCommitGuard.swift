import CryptoKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 部分ステージ／部分解除の失敗後（行組み直し前）および実行中連続コミット時に、
/// 外部変更の混入や意図しない暗黙 `add -A` を `.contentMismatch` で確実に拒否する実 git 回帰テスト。
extension ScmOwnWritesTests {
  /// 経路 (1): `stagePartial` / `unstagePartial` が外部 `git add` で CAS 失敗した直後（最新 status が行へ反映される前）
  /// にコミットしても、`changes.staged` 空時の暗黙 `add -A` を含めて `.contentMismatch` で拒否され何も書かない。
  func testFailedPartialStageAndUnstageBeforeRowRebuildRefuseCommitWithoutWriting() throws {
    // 1a. staged 空で partialStage が外部 git add により CAS 失敗 → 行反映前の commit を拒否（暗黙 add -A 抑止）
    let repo1 = try TempGitRepo()
    try repo1.write("a.txt", "1\n2\n")
    XCTAssertTrue(repo1.git(["add", "a.txt"]).isSuccess)
    XCTAssertTrue(repo1.git(["commit", "-qm", "init"]).isSuccess)
    let edited1 = Data("1\nTWO\n".utf8)
    try edited1.write(to: repo1.url("a.txt"))
    try repo1.write("other.txt", "unstaged-other\n")

    let panel1 = ScmPanel(root: repo1.root)
    panel1.isLive = true
    panel1.isShown = true
    defer {
      panel1.isShown = false
      panel1.isLive = false
    }
    pumpMain(
      until: { panel1.changes.staged.isEmpty && panel1.changes.changes.count == 2 }, "未ステージ 2 件")
    let staleOid1 = repo1.git(["rev-parse", ":a.txt"]).stdoutText
      .trimmingCharacters(in: .whitespacesAndNewlines)

    // 外部で a.txt へ秘密内容を git add して partialStage を CAS 失敗させる（行はまだ staged 空のまま）
    try repo1.write("a.txt", "SECRET_EXTERNAL\n2\n")
    XCTAssertTrue(repo1.git(["add", "a.txt"]).isSuccess)
    let head1 = repo1.head()
    let status1 = repo1.git(["status", "--porcelain"]).stdoutText
    panel1.stagePartial(
      GitPartialStage(
        path: "a.txt", expectedIndex: .blob(oid: staleOid1),
        expectedWorktree: .digest(Data(SHA256.hash(data: edited1))),
        selection: .init(oldLines: [1], newLines: [1])))
    panel1.isShown = false
    pumpMain(until: { panel1.control.operations.isEmpty }, timeout: 20, "partialStage 失敗完了")
    XCTAssertEqual(panel1.control.failure?.cause, .git(.contentMismatch))

    // 行組み直し前に commit を押しても外部 git add の unknown 素通り・暗黙 add -A を起こさず .contentMismatch で拒否される。
    panel1.isShown = true
    XCTAssertTrue(panel1.changes.staged.isEmpty, "前提: 行はまだ組み直されていない")
    panel1.control.message = "should-fail"
    panel1.commitSnapshot().commit()
    pumpMain(until: { panel1.control.operations.isEmpty }, timeout: 20, "失敗後 commit")
    XCTAssertEqual(panel1.control.failure, .init(kind: .commit, cause: .git(.contentMismatch)))
    XCTAssertEqual(repo1.head(), head1)
    XCTAssertEqual(repo1.git(["status", "--porcelain"]).stdoutText, status1)

    // 1b. partialUnstage が外部 git add で CAS 失敗 → 行反映前の commit でも外部変更が unknown 素通りしない。
    try verifyFailedPartialUnstageBeforeRowRebuild()
  }

  private func verifyFailedPartialUnstageBeforeRowRebuild() throws {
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
    let headOid = repo.git(["rev-parse", "HEAD:a.txt"]).stdoutText
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let seenIndexOid = repo.git(["rev-parse", ":a.txt"]).stdoutText
      .trimmingCharacters(in: .whitespacesAndNewlines)

    // 外部で別内容を git add してから partialUnstage を失敗させる。
    try repo.write("a.txt", "SECRET_OUTSIDE\n")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    let headBefore = repo.head()
    let statusBefore = repo.git(["status", "--porcelain"]).stdoutText

    panel.unstagePartial(
      GitPartialUnstage(
        path: "a.txt", originalPath: nil, expectedHead: .blob(oid: headOid),
        expectedIndex: .blob(oid: seenIndexOid), selection: .init(oldLines: [1], newLines: [1])))
    panel.isShown = false
    pumpMain(until: { panel.control.operations.isEmpty }, timeout: 20, "partialUnstage 失敗完了")
    XCTAssertEqual(panel.control.failure?.cause, .git(.contentMismatch))

    panel1CommitCheck(
      panel: panel, repo: repo, expectedHead: headBefore, expectedStatus: statusBefore)
  }

  private func panel1CommitCheck(
    panel: ScmPanel, repo: TempGitRepo, expectedHead: String, expectedStatus: String
  ) {
    panel.isShown = true
    panel.control.message = "must-not-commit-secret"
    panel.commitSnapshot().commit()
    pumpMain(until: { panel.control.operations.isEmpty }, timeout: 20, "失敗後 commit")
    XCTAssertEqual(panel.control.failure, .init(kind: .commit, cause: .git(.contentMismatch)))
    XCTAssertEqual(repo.head(), expectedHead)
    XCTAssertEqual(repo.git(["status", "--porcelain"]).stdoutText, expectedStatus)
  }

  /// 経路 (2): 実行中の `stagePartial` / `unstagePartial` の後ろへ連続で `commit` を積んだとき、
  /// 先行部分操作が外部 `git add` で CAS 失敗すれば後続コミットは git を叩かず `.contentMismatch` で即中断する。
  func testQueuedCommitAfterInFlightFailingPartialStageOrUnstageAbortsImmediately() throws {
    try verifyInFlightPartialStageThenCommit()
    try verifyInFlightPartialUnstageThenCommit()
  }

  private func verifyInFlightPartialStageThenCommit() throws {
    let fixture = try GitHangFixture()
    let clean = try fixture.installScript("clean-stage.sh", body: fixture.waitingBody + "\ncat")
    defer { fixture.release() }
    let root = GitWorktreeRoot.normalizedPath(fixture.root)
    try Data("*.slow filter=slow\n".utf8).write(to: URL(fileURLWithPath: root + "/.gitattributes"))
    try Data("a\nb\n".utf8).write(to: URL(fileURLWithPath: root + "/x.slow"))
    XCTAssertTrue(fixture.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(fixture.git(["commit", "-qm", "init"]).isSuccess)
    let origOid = fixture.git(["rev-parse", ":x.slow"]).stdoutText
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let worktreeBytes = Data("A\nB\n".utf8)
    try worktreeBytes.write(to: URL(fileURLWithPath: root + "/x.slow"))

    let panel = ScmPanel(root: root)
    panel.isLive = true
    panel.isShown = true
    defer {
      panel.isShown = false
      panel.isLive = false
    }
    pumpMain(until: { panel.changes.changes.map(\.path) == ["x.slow"] }, "変更検知")
    XCTAssertTrue(fixture.git(["config", "filter.slow.clean", clean]).isSuccess)

    panel.stagePartial(
      GitPartialStage(
        path: "x.slow", expectedIndex: .blob(oid: origOid),
        expectedWorktree: .digest(Data(SHA256.hash(data: worktreeBytes))),
        selection: .init(oldLines: [0], newLines: [0])))
    XCTAssertTrue(fixture.pumpUntilHung(), "前提: stagePartial が clean filter で停止中")

    // 実行中に外部が x.slow の index を別内容へ差し替えたうえで、連続コミットをキューへ積む。
    let extOid = GitRunner.shared.runSync(
      ["hash-object", "-w", "--stdin"], cwd: root, stdin: Data("SECRET_INDEX\n".utf8)
    ).stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
    XCTAssertTrue(
      fixture.git(["update-index", "--cacheinfo", "100644,\(extOid),x.slow"]).isSuccess)
    let headBefore = fixture.git(["rev-parse", "HEAD"]).stdoutText
      .trimmingCharacters(in: .whitespacesAndNewlines)

    panel.control.message = "queued-after-stage"
    panel.commitSnapshot().commit()
    fixture.release()
    pumpMain(until: { panel.control.operations.isEmpty }, timeout: 20, "連続コミット中断")

    XCTAssertEqual(panel.control.failure, .init(kind: .commit, cause: .git(.contentMismatch)))
    XCTAssertEqual(
      fixture.git(["rev-parse", "HEAD"]).stdoutText.trimmingCharacters(in: .whitespacesAndNewlines),
      headBefore, "外部変更がコミットされない")
    XCTAssertEqual(
      fixture.git(["rev-parse", ":x.slow"]).stdoutText.trimmingCharacters(
        in: .whitespacesAndNewlines),
      extOid)
  }

  private func verifyInFlightPartialUnstageThenCommit() throws {
    let fixture = try GitHangFixture()
    let clean = try fixture.installScript("clean-unstage.sh", body: fixture.waitingBody + "\ncat")
    defer { fixture.release() }
    let root = GitWorktreeRoot.normalizedPath(fixture.root)
    try Data("*.slow filter=slow\n".utf8).write(to: URL(fileURLWithPath: root + "/.gitattributes"))
    try Data("a\nb\n".utf8).write(to: URL(fileURLWithPath: root + "/x.slow"))
    XCTAssertTrue(fixture.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(fixture.git(["commit", "-qm", "init"]).isSuccess)
    let headOid = fixture.git(["rev-parse", "HEAD:x.slow"]).stdoutText
      .trimmingCharacters(in: .whitespacesAndNewlines)
    try Data("A\nB\n".utf8).write(to: URL(fileURLWithPath: root + "/x.slow"))
    XCTAssertTrue(fixture.git(["add", "x.slow"]).isSuccess)
    let stagedOid = fixture.git(["rev-parse", ":x.slow"]).stdoutText
      .trimmingCharacters(in: .whitespacesAndNewlines)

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
    XCTAssertTrue(fixture.pumpUntilHung(), "前提: unstagePartial が clean filter で停止中")

    let extOid = GitRunner.shared.runSync(
      ["hash-object", "-w", "--stdin"], cwd: root, stdin: Data("SECRET_UNSTAGE\n".utf8)
    ).stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
    XCTAssertTrue(
      fixture.git(["update-index", "--cacheinfo", "100644,\(extOid),x.slow"]).isSuccess)
    let headBefore = fixture.git(["rev-parse", "HEAD"]).stdoutText
      .trimmingCharacters(in: .whitespacesAndNewlines)

    panel.control.message = "queued-after-unstage"
    panel.commitSnapshot().commit()
    fixture.release()
    pumpMain(until: { panel.control.operations.isEmpty }, timeout: 20, "連続コミット中断")

    XCTAssertEqual(panel.control.failure, .init(kind: .commit, cause: .git(.contentMismatch)))
    XCTAssertEqual(
      fixture.git(["rev-parse", "HEAD"]).stdoutText.trimmingCharacters(in: .whitespacesAndNewlines),
      headBefore, "外部変更がコミットされない")
    XCTAssertEqual(
      fixture.git(["rev-parse", ":x.slow"]).stdoutText.trimmingCharacters(
        in: .whitespacesAndNewlines),
      extOid)
  }
}
