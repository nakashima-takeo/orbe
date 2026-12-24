import OrbeJobCore
import XCTest

/// 作業場を消してよいかの判断。
final class JobWorktreeTests: XCTestCase {
  /// 失うものの無い作業場。
  private static let clean = JobWorktreeFindings(
    listing: .init(lock: nil, innerWorktrees: []), unreferencedCommits: 0, submoduleCommits: 0,
    changes: .init(uncommitted: 0, untracked: 0), operation: JobWorktreeFindings.Operation.none)

  private func verdict(
    _ cleanup: JobLocation.Cleanup, after status: JobRunStatus = .succeeded,
    occupant: String? = nil,
    _ change: (inout JobWorktreeFindings) -> Void = { _ in }
  ) -> JobWorktree.Verdict {
    var findings = Self.clean
    change(&findings)
    return JobWorktree.verdict(cleanup, after: status, occupant: occupant, findings)
  }

  func testTheCleanupAndTheResultDecideFirst() {
    XCTAssertEqual(verdict(.removeOnSuccess), .remove)
    for (status, reason) in [
      (JobRunStatus.failed, "the run failed"), (.cancelled, "the run was cancelled"),
    ] {
      XCTAssertEqual(verdict(.removeOnSuccess, after: status), .keep(reason: reason))
      XCTAssertEqual(verdict(.removeAlways, after: status), .remove)
    }
    XCTAssertEqual(verdict(.keep), .keep(reason: nil))
  }

  /// 二度と戻せないものは、どの方針でも残す。
  func testWhatCannotBeRecoveredIsKeptUnderEveryCleanup() {
    let losses: [(String, (inout JobWorktreeFindings) -> Void)] = [
      ("it is locked", { $0.listing = .init(lock: "", innerWorktrees: []) }),
      ("it is locked: usb", { $0.listing = .init(lock: "usb", innerWorktrees: []) }),
      (
        "another worktree is inside it: /w/in",
        { $0.listing = .init(lock: nil, innerWorktrees: ["/w/in"]) }
      ),
      ("1 commit on no branch, tag or remote", { $0.unreferencedCommits = 1 }),
      ("2 submodule commits not on a remote", { $0.submoduleCommits = 2 }),
    ]
    for cleanup in [JobLocation.Cleanup.removeOnSuccess, .removeAlways] {
      for (reason, change) in losses {
        XCTAssertEqual(verdict(cleanup, change), .keep(reason: reason))
      }
      XCTAssertEqual(verdict(cleanup, occupant: "a tab"), .keep(reason: "a tab"))
    }
  }

  /// 途中の作業は、`removeAlways` なら一緒に消す。
  func testUnfinishedWorkIsRemovedOnlyByRemoveAlways() {
    let work: [(String, (inout JobWorktreeFindings) -> Void)] = [
      ("2 uncommitted files", { $0.changes = .init(uncommitted: 2, untracked: 1) }),
      ("1 untracked file", { $0.changes = .init(uncommitted: 0, untracked: 1) }),
      ("a rebase has not finished", { $0.operation = .stopped("rebase") }),
    ]
    for (reason, change) in work {
      XCTAssertEqual(verdict(.removeOnSuccess, change), .keep(reason: reason))
      XCTAssertEqual(verdict(.removeAlways, change), .remove)
    }
  }

  /// 確かめられなかったものは、無いとはみなさない。
  func testWhatCouldNotBeCheckedKeepsTheWorktree() {
    let unchecked: [(String, (inout JobWorktreeFindings) -> Void)] = [
      ("the worktrees of the repository", { $0.listing = nil }),
      ("its commits", { $0.unreferencedCommits = nil }),
      ("the commits of its submodules", { $0.submoduleCommits = nil }),
      ("its uncommitted changes", { $0.changes = nil }),
      ("for an unfinished git operation", { $0.operation = nil }),
    ]
    for cleanup in [JobLocation.Cleanup.removeOnSuccess, .removeAlways] {
      for (what, change) in unchecked {
        XCTAssertEqual(verdict(cleanup, change), .keep(reason: "could not check \(what)"))
      }
    }
  }

  func testBranchesDifferBetweenRunsAndSpellTheJob() throws {
    let run = try XCTUnwrap(UUID(uuidString: "0A1B2C3D-4E5F-4000-8000-000000000001"))
    XCTAssertEqual(JobWorktree.branch(job: "nightly", run: run), "orbe-job/nightly-0a1b2c3d4e5f")
  }
}
