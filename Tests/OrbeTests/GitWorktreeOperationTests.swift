import OrbeTestSupport
import XCTest

@testable import Orbe

final class GitWorktreeOperationTests: OrbeTestCase {
  private var dir: URL!
  private var repo: GitRepo!

  override func setUpWithError() throws {
    dir = TestScratch.caseDir
      .appendingPathComponent("orbe-op-repo-\(UUID().uuidString)")
    try TempGitRepo.place(at: dir)
    repo = try open()
  }

  func testStatusCountsSplitTrackedAndUntracked() throws {
    let path = try addWorktree("wt", branch: "feat/wt")
    XCTAssertEqual(try statusCounts(path), GitWorktreeStatusCounts(modified: 0, untracked: 0))

    try write(path, "a.txt", "dirty")
    try write(path, "memo.txt", "note")
    try write(path, "memo2.txt", "note")

    XCTAssertEqual(try statusCounts(path), GitWorktreeStatusCounts(modified: 1, untracked: 2))
  }

  func testConflictedRebaseIsDetected() throws {
    let path = try addWorktree("wt", branch: "feat/conflict")
    try makeDivergingCommits(at: path)
    XCTAssertFalse(gitIn(path, ["rebase", "main"]).isSuccess, "前提: コンフリクトで停止する")

    XCTAssertEqual(GitWorktreeOperationProbe.detect(worktreeAt: path), .inProgress(.rebase))
  }

  func testRebaseStoppedWithCleanStatusIsStillDetected() throws {
    let path = try addWorktree("wt", branch: "feat/rebase")
    try write(path, "b.txt", "1")
    XCTAssertTrue(gitIn(path, ["add", "-A"]).isSuccess)
    XCTAssertTrue(gitIn(path, ["commit", "-qm", "c1"]).isSuccess)
    XCTAssertFalse(gitIn(path, ["rebase", "--exec", "false", "main"]).isSuccess)

    XCTAssertEqual(
      try statusCounts(path), GitWorktreeStatusCounts(modified: 0, untracked: 0),
      "前提: 停止していても status は空＝status ベースの関門だけなら通ってしまう")
    XCTAssertEqual(
      GitWorktreeOperationProbe.detect(worktreeAt: path), .inProgress(.rebase),
      "gitdir を読めば停止中だと分かる")
  }

  func testStoppedMergeIsDetectedAsMerge() throws {
    let path = try addWorktree("wt", branch: "feat/merge")
    try makeDivergingCommits(at: path)
    XCTAssertFalse(gitIn(path, ["merge", "main"]).isSuccess, "前提: コンフリクトで停止する")

    XCTAssertEqual(GitWorktreeOperationProbe.detect(worktreeAt: path), .inProgress(.merge))
  }

  func testQuietWorktreeReportsNoOperation() throws {
    let path = try addWorktree("wt", branch: "feat/quiet")
    XCTAssertEqual(GitWorktreeOperationProbe.detect(worktreeAt: path), .none)
  }

  func testGitDirResolvesForBothLayouts() throws {
    let path = try addWorktree("wt", branch: "feat/layout")
    XCTAssertEqual(
      GitWorktreeOperationProbe.gitDir(worktreeAt: path),
      ((repo.commonDir as NSString).appendingPathComponent("worktrees/wt") as NSString)
        .standardizingPath,
      "リンク worktree は `.git` ファイルの gitdir: 行が指す先")
    XCTAssertEqual(
      GitWorktreeOperationProbe.gitDir(worktreeAt: dir.path),
      (dir.path as NSString).appendingPathComponent(".git"),
      "本体 worktree は `.git` ディレクトリそのもの")
    XCTAssertEqual(
      GitWorktreeOperationProbe.detect(worktreeAt: dir.appendingPathComponent("nowhere").path),
      .unknown, "読めなければ「判定できなかった」")
  }

  @discardableResult
  private func git(_ args: [String]) -> GitRunner.Output {
    GitRunner.shared.runSync(args, cwd: dir.path)
  }

  @discardableResult
  private func gitIn(_ cwd: String, _ args: [String]) -> GitRunner.Output {
    GitRunner.shared.runSync(args, cwd: cwd)
  }

  private func write(_ cwd: String, _ name: String, _ text: String) throws {
    try text.write(
      toFile: (cwd as NSString).appendingPathComponent(name), atomically: true, encoding: .utf8)
  }

  private func addWorktree(_ name: String, branch: String) throws -> String {
    let path = dir.appendingPathComponent(name).path
    XCTAssertTrue(git(["worktree", "add", "-q", path, "-b", branch]).isSuccess)
    return path
  }

  private func makeDivergingCommits(at path: String) throws {
    try write(path, "a.txt", "theirs")
    XCTAssertTrue(gitIn(path, ["add", "-A"]).isSuccess)
    XCTAssertTrue(gitIn(path, ["commit", "-qm", "theirs"]).isSuccess)
    try write(dir.path, "a.txt", "ours")
    XCTAssertTrue(git(["add", "-A"]).isSuccess)
    XCTAssertTrue(git(["commit", "-qm", "ours"]).isSuccess)
  }

  private func statusCounts(_ path: String) throws -> GitWorktreeStatusCounts? {
    var counts: GitWorktreeStatusCounts?
    let done = expectation(description: "worktreeStatusCounts")
    repo.worktreeStatusCounts(at: path) {
      counts = $0
      done.fulfill()
    }
    wait(for: [done], timeout: 20)
    return counts
  }

  private func open() throws -> GitRepo {
    var opened: GitRepo?
    let done = expectation(description: "GitRepo.open")
    GitRepo.open(cwd: dir.path) {
      opened = $0
      done.fulfill()
    }
    wait(for: [done], timeout: 20)
    return try XCTUnwrap(opened)
  }
}
