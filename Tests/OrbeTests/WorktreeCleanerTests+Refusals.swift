import XCTest

@testable import Orbe

extension WorktreeCleanerTests {
  func testOnlyALostWorktreeIsDeletedWithTheOperationConfirmed() throws {
    let wt = try addWorktree("wt-stopped", branch: "topic")
    XCTAssertTrue(
      git(["-C", wt.path, "commit", "-q", "--allow-empty", "-m", "topic"]).isSuccess)
    XCTAssertFalse(git(["-C", wt.path, "rebase", "--exec", "false", "main"]).isSuccess)
    let gitDir = try XCTUnwrap(GitWorktreeOperationProbe.gitDir(worktreeAt: wt.path))
    let tip = git(["rev-parse", "topic"]).stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
    func delete(confirming operation: GitWorktreeOperationState) throws -> CleanOutcome? {
      try run([
        CleanDeleteRequest(
          path: wt.path, branch: "topic", head: tip, operation: operation, deleteBranch: true)
      ])[wt.path]
    }
    let refused = CleanOutcome.failed(CleanFailure(step: .operationInProgress, log: ""))
    XCTAssertEqual(try delete(confirming: .inProgress(.rebase)), refused, "実体のある worktree")

    try FileManager.default.removeItem(atPath: wt.path)
    cleaner = makeCleaner(prunablePaths: [wt.path])
    for other in [GitWorktreeOperationState.none, .unknown, .inProgress(.bisect)] {
      XCTAssertEqual(try delete(confirming: other), refused, "\(other)")
    }
    XCTAssertTrue(FileManager.default.fileExists(atPath: gitDir))
    XCTAssertTrue(git(["show-ref", "--verify", "--quiet", "refs/heads/topic"]).isSuccess)

    XCTAssertEqual(
      try delete(confirming: .inProgress(.rebase)), .succeeded(branch: "topic", pruned: true))
    XCTAssertFalse(FileManager.default.fileExists(atPath: gitDir))
    XCTAssertFalse(git(["show-ref", "--verify", "--quiet", "refs/heads/topic"]).isSuccess)
  }

  func testALockedWorktreeIsKeptWithTheReasonFromGit() throws {
    let wt = try addWorktree("wt-locked", branch: "feat/locked")
    XCTAssertTrue(git(["worktree", "lock", "--reason", "volume", wt.path]).isSuccess)

    guard case .failed(let failure) = try run([wt.request(deleteBranch: true)])[wt.path] else {
      return XCTFail("ロック中の worktree の削除は失敗として返す必要があります")
    }
    XCTAssertEqual(failure.step, .worktree)
    XCTAssertTrue(failure.log.contains("volume"), failure.log)
    XCTAssertTrue(FileManager.default.fileExists(atPath: wt.path))
    XCTAssertTrue(git(["show-ref", "--verify", "--quiet", "refs/heads/feat/locked"]).isSuccess)
  }
}
