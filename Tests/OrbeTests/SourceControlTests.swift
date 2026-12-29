import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class SourceControlTests: OrbeTestCase {
  var repo: TempGitRepo!
  var files: RootFiles!
  var control: SourceControl!

  override func setUpWithError() throws {
    repo = try TempGitRepo()
    repo.addOrigin()
    files = RootFiles.shared(for: repo.root)
    pumpMain(until: { self.files.status != nil }, "status の初回取得")
    control = SourceControl.shared(for: repo.root)
  }

  private func idle(_ message: String) {
    pumpMain(until: { self.control.operations.isEmpty }, timeout: 20, message)
  }

  func testCommitClearsTheMessageAndFailuresClearOnTheNextOperation() throws {
    control.message = "nothing staged"
    control.commit(.staged())
    idle("ステージ済みの無いコミット")
    XCTAssertEqual(control.message, "nothing staged")
    XCTAssertNotNil(control.failure)
    try repo.write("a.txt", "two\n")
    control.stage([GitStatus.Row(path: "a.txt", originalPath: nil)])
    XCTAssertNil(control.failure)
    idle("ステージ")
    control.message = "second"
    control.commit(.staged("a.txt"))
    idle("コミット")
    XCTAssertEqual(control.message, "")
    XCTAssertNil(control.failure)
    XCTAssertEqual(repo.git(["log", "-1", "--format=%s"]).stdoutText, "second\n")
  }

  func testAMessageEditedDuringTheCommitIsKept() throws {
    try repo.write("a.txt", "two\n")
    control.stage([GitStatus.Row(path: "a.txt", originalPath: nil)])
    idle("ステージ")
    control.message = "first"
    control.commit(.staged("a.txt"))
    control.message = "first, then more"
    idle("コミット")
    XCTAssertEqual(repo.git(["log", "-1", "--format=%s"]).stdoutText, "first\n")
    XCTAssertEqual(control.message, "first, then more")
  }

  func testCommitAndPushDoesNotPushWhenTheCommitFails() throws {
    try repo.write("b.txt", "b\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "unpushed"]).isSuccess)
    let origin = repo.git(["rev-parse", "origin/main"]).stdoutText
    control.message = "nothing staged"
    control.commitAndPush(.staged())
    idle("ステージ済みの無いコミットしてプッシュ")
    XCTAssertEqual(control.failure?.kind, .commitAndPush)
    XCTAssertEqual(
      repo.git(["ls-remote", "origin", "main"]).stdoutText.prefix(40), origin.prefix(40))
  }

  func testTheRunningCardShowsTheRunningOperationAndStopLeavesNoLock() throws {
    let hook = repo.dir.appendingPathComponent(".git/hooks/pre-commit")
    try Data("#!/bin/sh\nsleep 60\n".utf8).write(to: hook)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
    try repo.write("a.txt", "two\n")
    try repo.write("b.txt", "b\n")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    pumpMain(until: { self.files.status?.entries["a.txt"]?.staged != nil }, "ステージ済み")
    control.message = "hang"
    control.commit(.staged("a.txt"))
    control.stage([GitStatus.Row(path: "b.txt", originalPath: nil)])
    pumpMain(until: { self.control.cardOperation != nil }, "実行中の札")
    XCTAssertEqual(control.cardOperation?.kind, .commit)
    XCTAssertEqual(control.operations.count, 2)
    control.cardOperation?.stop()
    idle("止めたコミットと後ろのステージ")
    XCTAssertNil(control.failure)
    XCTAssertEqual(control.message, "hang")
    XCTAssertFalse(
      FileManager.default.fileExists(
        atPath: repo.dir.appendingPathComponent(".git/index.lock").path))
  }

  func testSyncPullsThenPushesAndAMissingUpstreamIsRecorded() throws {
    XCTAssertTrue(repo.git(["config", "pull.rebase", "false"]).isSuccess)
    try repo.advanceOrigin(writing: "c.txt", "c\n")
    try repo.write("d.txt", "d\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "local"]).isSuccess)
    XCTAssertTrue(repo.git(["fetch", "-q"]).isSuccess)
    control.sync()
    idle("同期")
    XCTAssertNil(control.failure)
    XCTAssertEqual(
      repo.git(["rev-parse", "origin/main"]).stdoutText, repo.git(["rev-parse", "HEAD"]).stdoutText)
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "lonely"]).isSuccess)
    pumpMain(until: { self.files.status?.branch?.name == "lonely" }, "ブランチ")
    control.pull()
    idle("upstream の無いプル")
    XCTAssertEqual(control.failure, SourceControl.Failure(kind: .pull, cause: .git(.noUpstream)))
  }
}
