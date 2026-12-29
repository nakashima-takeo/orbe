import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class RootFilesWritesTests: OrbeTestCase {
  var repo: TempGitRepo!

  override func setUpWithError() throws {
    repo = try TempGitRepo()
  }

  func finish(
    _ files: RootFiles, _ start: (@escaping (GitWriteFailure?) -> Void) -> RootFiles.Write,
    file: StaticString = #filePath, line: UInt = #line
  ) -> WriteOutcome {
    let outcome = WriteOutcome(files)
    _ = start(outcome.receive)
    pumpMain(until: { outcome.finished }, timeout: 20, "書き込みの完了", file: file, line: line)
    return outcome
  }

  private func entry(_ outcome: WriteOutcome, _ path: String) -> GitStatus.Entry? {
    outcome.statusAtCompletion?.entries[path]
  }

  func testStageAndUnstageFollowEveryKindOfRow() throws {
    try repo.write("gone.txt", "g\n")
    try repo.write("old.txt", "rename me\n")
    try repo.write("star*.txt", "s\n")
    try repo.write("star1.txt", "decoy\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "more"]).isSuccess)
    try repo.write("a.txt", "changed\n")
    try FileManager.default.removeItem(atPath: repo.root + "/gone.txt")
    try repo.write("new/inner.txt", "n\n")
    try repo.write(":colon.txt", "c\n")
    try FileManager.default.moveItem(
      atPath: repo.root + "/old.txt", toPath: repo.root + "/moved.txt")
    try repo.write("star*.txt", "s2\n")
    try repo.write("star1.txt", "decoy2\n")
    let files = repo.files()
    let rows = [
      "a.txt", "gone.txt", "new/inner.txt", ":colon.txt", "moved.txt", "old.txt", "star*.txt",
      "vanished.txt",
    ]
    .map { GitStatus.Row(path: $0, originalPath: nil) }

    let staged = finish(files) { files.stage(rows, completion: $0) }
    XCTAssertNil(staged.failure)
    XCTAssertEqual(entry(staged, "a.txt"), GitStatus.Entry(staged: .modified, unstaged: nil))
    XCTAssertEqual(entry(staged, "gone.txt"), gone(staged: .deleted, unstaged: nil))
    XCTAssertEqual(entry(staged, "new/inner.txt"), addedEntry)
    XCTAssertEqual(entry(staged, ":colon.txt"), addedEntry)
    XCTAssertEqual(
      entry(staged, "moved.txt"),
      GitStatus.Entry(staged: .renamed, unstaged: nil, originalPath: "old.txt"))
    XCTAssertEqual(entry(staged, "star*.txt"), GitStatus.Entry(staged: .modified, unstaged: nil))
    XCTAssertEqual(
      entry(staged, "star1.txt"), GitStatus.Entry(staged: nil, unstaged: .modified),
      "名前は glob にならない")

    let status = try XCTUnwrap(files.status)
    let unstaged = finish(files) {
      files.unstage(
        ["a.txt", "gone.txt", "moved.txt", ":colon.txt"].map(status.row), completion: $0)
    }
    XCTAssertNil(unstaged.failure)
    XCTAssertEqual(entry(unstaged, "a.txt"), GitStatus.Entry(staged: nil, unstaged: .modified))
    XCTAssertEqual(entry(unstaged, "gone.txt"), gone(staged: nil, unstaged: .deleted))
    XCTAssertEqual(entry(unstaged, ":colon.txt"), untrackedEntry)
    XCTAssertEqual(
      entry(unstaged, "moved.txt"), untrackedEntry,
      "rename の行の解除は元パスの削除の側も解く")
    XCTAssertEqual(
      entry(unstaged, "old.txt"), gone(staged: nil, unstaged: .deleted),
      "元パスは index に戻り、作業ツリーで消えた形になる")
    XCTAssertEqual(entry(unstaged, "new/inner.txt")?.staged, .added, "選ばなかった行は動かない")
  }

  func testStageAndUnstageWorkBeforeTheFirstCommit() throws {
    let fresh = try TempGitRepo(initialCommit: false)
    try fresh.write("first.txt", "f\n")
    let files = fresh.files()
    let row = GitStatus.Row(path: "first.txt", originalPath: nil)

    let staged = finish(files) { files.stage([row], completion: $0) }
    XCTAssertNil(staged.failure)
    XCTAssertEqual(staged.statusAtCompletion?.entries["first.txt"]?.staged, .added)

    let unstaged = finish(files) { files.unstage([row], completion: $0) }
    XCTAssertNil(unstaged.failure)
    XCTAssertEqual(unstaged.statusAtCompletion?.entries["first.txt"]?.unstaged, .untracked)
  }

  func testDiscardRestoresTheIndexVersionAndKeepsWhatIsStaged() throws {
    try repo.write("a.txt", "staged\n")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    try repo.write("a.txt", "staged then edited\n")
    let files = repo.files()

    let discarded = finish(files) {
      files.discard(files.status!.discarding("a.txt"), completion: $0)
    }
    XCTAssertNil(discarded.failure)
    XCTAssertEqual(entry(discarded, "a.txt"), GitStatus.Entry(staged: .modified, unstaged: nil))
    XCTAssertEqual(try String(contentsOfFile: repo.root + "/a.txt", encoding: .utf8), "staged\n")
  }

  func testDiscardMovesAnUntrackedFileToTheTrash() throws {
    let name = "untracked.txt"
    try repo.write(name, "keep me recoverable\n")
    let files = repo.files()
    let trashed = try XCTUnwrap(Trash.directoryOverride).appendingPathComponent(name)

    let discarded = finish(files) { files.discard(files.status!.discarding(name), completion: $0) }
    XCTAssertNil(discarded.failure)
    XCTAssertNil(entry(discarded, name))
    XCTAssertFalse(FileManager.default.fileExists(atPath: repo.root + "/" + name), "元の場所から消える")
    XCTAssertEqual(
      try String(contentsOf: trashed, encoding: .utf8), "keep me recoverable\n", "ゴミ箱にある")
  }

  func testRenameRowsLeaveAFileRecreatedAtTheOriginalPathAlone() throws {
    let body = (1...10).map { "line \($0)\n" }.joined()
    try repo.write("old.txt", body)
    XCTAssertTrue(repo.git(["add", "old.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "old"]).isSuccess)
    XCTAssertTrue(repo.git(["mv", "old.txt", "moved.txt"]).isSuccess)
    try repo.write("moved.txt", body + "edited\n")
    try repo.write("old.txt", "someone else\n")
    let files = repo.files()

    let staged = finish(files) { files.stage([files.status!.row("moved.txt")], completion: $0) }
    XCTAssertNil(staged.failure)
    XCTAssertEqual(
      entry(staged, "moved.txt"),
      GitStatus.Entry(staged: .renamed, unstaged: nil, originalPath: "old.txt"))
    XCTAssertEqual(entry(staged, "old.txt"), untrackedEntry)

    try repo.write("moved.txt", body + "edited again\n")
    pumpMain(until: { files.status?.entries["moved.txt"]?.unstaged == .modified }, "編集が「変更」に出る")
    let discarded = finish(files) {
      files.discard(files.status!.discarding("moved.txt"), completion: $0)
    }
    XCTAssertNil(discarded.failure)
    XCTAssertEqual(
      try String(contentsOfFile: repo.root + "/moved.txt", encoding: .utf8), body + "edited\n")
    XCTAssertEqual(
      try String(contentsOfFile: repo.root + "/old.txt", encoding: .utf8), "someone else\n",
      "元パスの別のファイルはゴミ箱へ行かない")
  }

  func testDiscardingAnIntentToAddFileMovesItToTheTrash() throws {
    try repo.write("intended.txt", "keep me\n")
    XCTAssertTrue(repo.git(["add", "-N", "intended.txt"]).isSuccess)
    let files = repo.files()
    let trashed = try XCTUnwrap(Trash.directoryOverride)
      .appendingPathComponent("intended.txt")

    let discarded = finish(files) {
      files.discard(files.status!.discarding("intended.txt"), completion: $0)
    }
    XCTAssertNil(discarded.failure)
    XCTAssertNil(entry(discarded, "intended.txt"), "index からも外れる")
    XCTAssertFalse(FileManager.default.fileExists(atPath: repo.root + "/intended.txt"))
    XCTAssertEqual(try String(contentsOf: trashed, encoding: .utf8), "keep me\n")
  }

  func testCommitTakesOnlyTheStagedPartAndKeepsTheMessageAsWritten() throws {
    try repo.write("a.txt", "staged\n")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    try repo.write("b.txt", "not staged\n")
    let files = repo.files()

    let committed = finish(files) {
      files.commit(
        message: "\n\nTitle  \n\n# not a comment\nbody\n\n", content: .staged("a.txt"),
        completion: $0)
    }
    XCTAssertNil(committed.failure)
    XCTAssertEqual(
      repo.git(["log", "-1", "--format=%B"]).stdoutText, "Title\n\n# not a comment\nbody\n\n")
    XCTAssertEqual(repo.git(["show", "--name-only", "--format=", "HEAD"]).stdoutText, "a.txt\n")
    XCTAssertNil(entry(committed, "a.txt"), "完了の時点で clean")
    XCTAssertEqual(entry(committed, "b.txt")?.unstaged, .untracked)
    XCTAssertEqual(committed.statusAtCompletion?.branch?.commit, repo.head())
  }

  func testCommittingNothingFailsWithGitsReason() throws {
    let files = repo.files()
    let committed = finish(files) {
      files.commit(message: "empty", content: .staged(), completion: $0)
    }
    guard case .reason(let reason) = committed.failure else {
      return XCTFail("理由つきの失敗: \(String(describing: committed.failure))")
    }
    XCTAssertTrue(reason.contains("nothing to commit"), reason)
  }

  func testAmendReplacesTheLastCommit() throws {
    let message = "Title\n\n# not a comment\n"
    XCTAssertTrue(
      repo.git(["commit", "-q", "--amend", "--cleanup=verbatim", "-m", message]).isSuccess)
    XCTAssertTrue(repo.git(["config", "commit.cleanup", "strip"]).isSuccess)
    let files = repo.files()
    let before = repo.head()
    try repo.write("a.txt", "amended\n")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)

    let kept = finish(files) {
      files.commit(message: "  \n", content: .staged("a.txt"), amend: true, completion: $0)
    }
    XCTAssertNil(kept.failure)
    XCTAssertNotEqual(repo.head(), before)
    XCTAssertEqual(repo.git(["log", "-1", "--format=%B"]).stdoutText, message + "\n")
    XCTAssertEqual(repo.git(["rev-list", "--count", "HEAD"]).stdoutText, "1\n", "積まずに差し替える")
    XCTAssertEqual(repo.git(["show", "HEAD:a.txt"]).stdoutText, "amended\n")

    let renamed = finish(files) {
      files.commit(message: "renamed", content: .staged(), amend: true, completion: $0)
    }
    XCTAssertNil(renamed.failure)
    XCTAssertEqual(repo.git(["log", "-1", "--format=%s"]).stdoutText, "renamed\n")
  }

  func testUndoingTheLastCommitKeepsItsContentStaged() throws {
    let first = repo.head()
    try repo.write("b.txt", "b\n")
    XCTAssertTrue(repo.git(["add", "b.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "second"]).isSuccess)
    let files = repo.files()

    let undone = finish(files) { files.undoLastCommit(head: .movedByOwnWrite, completion: $0) }
    XCTAssertNil(undone.failure)
    XCTAssertEqual(repo.head(), first)
    XCTAssertEqual(entry(undone, "b.txt"), addedEntry)
    XCTAssertEqual(undone.statusAtCompletion?.branch?.commit, first)

    XCTAssertTrue(repo.git(["commit", "-qm", "second again"]).isSuccess)
    XCTAssertTrue(repo.git(["reset", "-q", "--hard", first]).isSuccess)
    let root = finish(files) { files.undoLastCommit(head: .movedByOwnWrite, completion: $0) }
    XCTAssertNil(root.failure)
    XCTAssertEqual(
      root.statusAtCompletion?.branch, GitStatus.Branch(name: "main", commit: nil, upstream: nil),
      "初回コミット前に戻る")
    XCTAssertEqual(entry(root, "a.txt"), addedEntry)
  }

  func testUserHooksAndSigningStillApply() throws {
    let key = TestScratch.caseDir.appendingPathComponent("signing-key").path
    let keygen = Process()
    keygen.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
    keygen.arguments = ["-q", "-t", "ed25519", "-N", "", "-f", key]
    try keygen.run()
    keygen.waitUntilExit()
    XCTAssertEqual(keygen.terminationStatus, 0, "前提: 署名の鍵を作れる")
    for args in [
      ["config", "gpg.format", "ssh"], ["config", "user.signingkey", key],
      ["config", "commit.gpgsign", "true"],
    ] {
      XCTAssertTrue(repo.git(args).isSuccess)
    }
    let marker = repo.root + "/.git/pre-commit-ran"
    try repo.write(".git/hooks/pre-commit", "#!/bin/sh\n: > \"\(marker)\"\n")
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o755], ofItemAtPath: repo.root + "/.git/hooks/pre-commit")
    try repo.write("a.txt", "signed\n")
    XCTAssertTrue(repo.git(["add", "a.txt"]).isSuccess)
    let files = repo.files()

    let committed = finish(files) {
      files.commit(message: "signed", content: .staged("a.txt"), completion: $0)
    }
    XCTAssertNil(committed.failure)
    XCTAssertTrue(FileManager.default.fileExists(atPath: marker), "pre-commit が走った")
    XCTAssertTrue(repo.git(["cat-file", "commit", "HEAD"]).stdoutText.contains("gpgsig"), "署名された")
  }

  func testACompletionDoesNotWaitForAStuckBaseline() throws {
    let fixture = try GitHangFixture()
    let smudge = try fixture.installScript("smudge.sh", body: fixture.waitingBody)
    defer { fixture.release() }
    try repo.write(".gitattributes", "*.slow filter=slow\n")
    try repo.write("x.slow", "slow\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "slow"]).isSuccess)
    XCTAssertTrue(repo.git(["config", "filter.slow.smudge", smudge]).isSuccess)
    let files = repo.files()
    let watcher = RootFilesTests.Recorder()
    files.addObserver(watcher, interest: repo.url("x.slow"))
    XCTAssertTrue(fixture.pumpUntilHung(), "前提: baseline の smudge が止まっている")

    try repo.write("b.txt", "b\n")
    let started = Date()
    let staged = finish(files) {
      files.stage([GitStatus.Row(path: "b.txt", originalPath: nil)], completion: $0)
    }
    XCTAssertLessThan(Date().timeIntervalSince(started), 5, "smudge の後ろに並ばない")
    XCTAssertNil(staged.failure)
    XCTAssertEqual(entry(staged, "b.txt")?.staged, .added)
  }

  func testACompletionDoesNotRideAStatusReadStartedBeforeTheWrite() throws {
    let fixture = try GitHangFixture()
    let clean = try fixture.installScript("clean.sh", body: fixture.waitingBody)
    defer { fixture.release() }
    try repo.write(".gitattributes", "*.slow filter=slow\n")
    try repo.write("x.slow", "slow\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "slow"]).isSuccess)
    try FileManager.default.setAttributes(
      [.modificationDate: Date().addingTimeInterval(-3600)], ofItemAtPath: repo.root + "/x.slow")
    XCTAssertTrue(repo.git(["update-index", "--refresh"]).isSuccess)
    let files = repo.files()
    XCTAssertTrue(repo.git(["config", "filter.slow.clean", clean]).isSuccess)
    try repo.write("x.slow", "slow\n")
    XCTAssertTrue(fixture.pumpUntilHung(), "前提: 書き込みの前に始まった status が止まっている")

    try repo.write("b.txt", "b\n")
    let outcome = WriteOutcome(files)
    files.stage([GitStatus.Row(path: "b.txt", originalPath: nil)], completion: outcome.receive)
    pumpMain(until: { !files.isWriting }, timeout: 10, "前提: 完了が status の取り直しを待ち始める")
    fixture.release()

    pumpMain(until: { outcome.finished }, timeout: 20, "書き込みの完了")
    XCTAssertNil(outcome.failure)
    XCTAssertEqual(outcome.statusAtCompletion?.entries["b.txt"]?.staged, .added)
  }

  func testAnUnmanagedRootRefusesWrites() throws {
    let outside = TestScratch.caseDir.appendingPathComponent("plain-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    let files = RootFiles(root: GitWorktreeRoot.normalizedPath(outside.path))
    pumpMain(until: { files.isResolved })
    XCTAssertEqual(
      finish(files) { files.commit(message: "x", content: .staged(), completion: $0) }.failure,
      .notManaged)
  }
}

extension RootFilesWritesTests {
  func finish(
    _ files: RootFiles, _ start: (@escaping (GitCommitOutcome) -> Void) -> RootFiles.Write,
    file: StaticString = #filePath, line: UInt = #line
  ) -> WriteOutcome {
    let outcome = WriteOutcome(files)
    _ = start(outcome.receive)
    pumpMain(until: { outcome.finished }, timeout: 20, "コミットの完了", file: file, line: line)
    return outcome
  }
}

private func gone(staged: GitStatus.Change?, unstaged: GitStatus.Change?) -> GitStatus.Entry {
  GitStatus.Entry(staged: staged, unstaged: unstaged, workingTree: .absent)
}

private let addedEntry = GitStatus.Entry(staged: .added, unstaged: nil, head: .absent)
private let untrackedEntry = GitStatus.Entry(staged: nil, unstaged: .untracked, head: .absent)
