import OrbeTestSupport
import XCTest

@testable import Orbe

/// worktree の作成と削除の順番待ち。
final class GitWorktreeQueueTests: OrbeTestCase {
  /// 番の来た順と、番を終える閉包。
  private final class Turns {
    private(set) var begun: [String] = []
    private var leaves: [String: () -> Void] = [:]

    func enter(
      _ name: String, _ repository: String = "/repo/.git", handle: GitRunner.Handle = .init()
    ) {
      GitWorktreeQueue.enter(repository, handle: handle) { leave in
        self.begun.append(name)
        self.leaves[name] = leave
      }
    }

    func leave(_ name: String) { leaves.removeValue(forKey: name)?() }
  }

  func testTurnsOfTheSameRepositoryComeOneAtATimeInOrder() {
    let turns = Turns()
    for name in ["a", "b", "c"] { turns.enter(name) }
    turns.enter("other", "/other/.git")
    XCTAssertEqual(turns.begun, ["a", "other"], "違うリポジトリは待たせない")
    turns.leave("a")
    XCTAssertEqual(turns.begun, ["a", "other", "b"])
    turns.leave("b")
    turns.leave("c")
    turns.leave("other")
    turns.enter("later")
    XCTAssertEqual(turns.begun, ["a", "other", "b", "c", "later"], "空いた列は待たせない")
    turns.leave("later")
  }

  /// 止めたものは待たずに抜け、列の順番を崩さない。
  func testACancelledTurnLeavesTheLineWithoutWaiting() {
    let turns = Turns()
    let handle = GitRunner.Handle()
    turns.enter("a")
    turns.enter("cancelled", handle: handle)
    turns.enter("b")
    handle.cancel()
    nextTurn()
    XCTAssertEqual(turns.begun, ["a", "cancelled"])
    turns.leave("cancelled")
    XCTAssertEqual(turns.begun, ["a", "cancelled"], "まだ a の番")
    turns.leave("a")
    XCTAssertEqual(turns.begun, ["a", "cancelled", "b"])
    turns.enter("already cancelled", handle: handle)
    XCTAssertEqual(turns.begun.last, "already cancelled")
    turns.leave("already cancelled")
    turns.leave("b")
  }

  /// 番が来た後に止めても、番は `body` が終えるまで続く。
  func testCancellingTheCurrentTurnDoesNotStartTheNext() {
    let turns = Turns()
    let handle = GitRunner.Handle()
    turns.enter("a", handle: handle)
    turns.enter("b")
    handle.cancel()
    nextTurn()
    XCTAssertEqual(turns.begun, ["a"])
    turns.leave("a")
    XCTAssertEqual(turns.begun, ["a", "b"])
    turns.leave("b")
  }
}

/// 作成と削除を、実際の git で順番に行う。
final class GitWorktreeQueueingTests: OrbeTestCase {
  /// 削除の確認は、前の作成が終わってから行う。
  @MainActor
  func testARemovalIsCheckedAfterTheCreationBeforeItEnds() throws {
    let fixture = try GitHangFixture()
    try fixture.installHook("post-checkout", body: fixture.waitingBody)
    let repo = try XCTUnwrap(
      try gitResult { GitRepo.open(cwd: fixture.root, completion: $0) })
    let removed = fixture.dir.appendingPathComponent("removed").path
    XCTAssertTrue(fixture.git(["worktree", "add", "--no-checkout", "-q", removed]).isSuccess)
    var events: [String] = []
    repo.addWorktree(
      path: fixture.worktreePath, base: "main",
      newBranch: GitNewBranch(name: "created", tracksBase: false), mainWorktree: fixture.root
    ) { events.append($0 == nil ? "created" : "failed") }
    XCTAssertTrue(fixture.pumpUntilHung())
    repo.removeWorktree(
      path: removed,
      unless: { (verdict: @escaping (Never?) -> Void) in
        events.append("checked")
        verdict(nil)
      },
      completion: { (_: GitWorktreeRemoval<Never>) in events.append("removed") })
    XCTAssertTrue(holds(for: 0.2) { events.isEmpty })
    fixture.release()
    pumpMain(until: { events.count == 3 })
    XCTAssertEqual(events.last, "removed")
    XCTAssertFalse(FileManager.default.fileExists(atPath: removed))
  }

  /// 止めると、git を最後まで待たずに返り、作りかけを消せる。
  @MainActor
  func testACancelledCreationLeavesNothingAfterDiscarding() throws {
    let fixture = try GitHangFixture()
    try fixture.installHook("post-checkout", body: fixture.waitingBody)
    let repo = try XCTUnwrap(
      try gitResult { GitRepo.open(cwd: fixture.root, completion: $0) })
    let handle = GitRunner.Handle()
    let mark = GitCreationMark(creator: "test")
    var failure: GitFailure?
    repo.addWorktree(
      GitMarkedWorktree(
        path: fixture.worktreePath, branch: "created", commit: "main", mainWorktree: fixture.root,
        mark: mark),
      handle: handle
    ) { failure = $0 }
    XCTAssertTrue(fixture.pumpUntilHung())
    handle.cancel()
    pumpMain(until: { failure != nil })
    XCTAssertEqual(
      try gitResult {
        repo.discardWorktree(path: fixture.worktreePath, mark: mark, completion: $0)
      }, .discarded)
    XCTAssertEqual(GitWorktreeCondition(ofWorktreeAt: fixture.worktreePath), .missing)
  }
}
