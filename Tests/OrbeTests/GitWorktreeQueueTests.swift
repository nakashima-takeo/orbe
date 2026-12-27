import OrbeTestSupport
import XCTest

@testable import Orbe

final class GitWorktreeQueueTests: OrbeTestCase {
  private final class Turns {
    private(set) var begun: [String] = []
    private(set) var leased: [String: Bool] = [:]
    private var leaves: [String: () -> Void] = [:]

    func enter(
      _ name: String, _ repository: String = "/repo/.git", handle: GitRunner.Handle = .init()
    ) {
      GitWorktreeQueue.enter(repository, handle: handle) { lease, leave in
        self.begun.append(name)
        self.leased[name] = lease != nil
        self.leaves[name] = leave
      }
    }

    func read(
      _ name: String, _ repository: String = "/repo/.git", handle: GitRunner.Handle = .init()
    ) {
      GitWorktreeQueue.read(repository, handle: handle) { lease, leave in
        self.begun.append(name)
        self.leased[name] = lease != nil
        self.leaves[name] = leave
      }
    }

    func leave(_ name: String) { leaves.removeValue(forKey: name)?() }

    func callLeaveTwice(_ name: String) {
      guard let fn = leaves.removeValue(forKey: name) else { return }
      fn()
      fn()
    }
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

  func testReadsShareAndRespectFIFOWithWritesAndCancellation() {
    let turns = Turns()
    turns.read("r1")
    turns.read("r2")
    XCTAssertEqual(turns.begun, ["r1", "r2"], "読取同士は並走する")
    XCTAssertEqual(turns.leased["r1"], true)
    XCTAssertEqual(turns.leased["r2"], true)

    let cancelledWrite = GitRunner.Handle()
    turns.enter("w1", handle: cancelledWrite)
    turns.read("r3")
    XCTAssertEqual(turns.begun, ["r1", "r2"], "書込が待っている間は後続の読取も待つ")

    cancelledWrite.cancel()
    nextTurn()
    XCTAssertEqual(turns.begun, ["r1", "r2", "w1", "r3"], "待機中の書込が止まると後続の読取が即始まる")
    XCTAssertEqual(turns.leased["w1"], false)
    XCTAssertEqual(turns.leased["r3"], true)

    turns.enter("w2")
    turns.read("r4")
    turns.callLeaveTwice("r1")
    turns.leave("r2")
    XCTAssertEqual(turns.begun, ["r1", "r2", "w1", "r3"], "全読取の完了まで書込は待つ")
    turns.leave("r3")
    XCTAssertEqual(turns.begun, ["r1", "r2", "w1", "r3", "w2"])
    turns.leave("w2")
    XCTAssertEqual(turns.begun, ["r1", "r2", "w1", "r3", "w2", "r4"])
    turns.leave("r4")
  }
}

final class GitWorktreeQueueingTests: OrbeTestCase {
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
      unless: { (_: GitWorktreeQueue.Lease, verdict: @escaping (Never?) -> Void) in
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
        repo.discardWorktree(
          path: fixture.worktreePath, mark: mark, gitHasWritten: false, completion: $0)
      }, .discarded)
    XCTAssertEqual(GitWorktreeCondition(ofWorktreeAt: fixture.worktreePath), .missing)
  }

  @MainActor
  func testDiscardingWaitsForItsTurn() throws {
    let fixture = try TempGitRepo()
    let repo = try fixture.open()
    let path = fixture.root + "-wt"
    let mark = GitCreationMark(creator: "test")
    XCTAssertNil(
      try gitResult {
        repo.addWorktree(
          GitMarkedWorktree(
            path: path, branch: "made", commit: "main", mainWorktree: fixture.root, mark: mark),
          handle: .init(), completion: $0)
      })
    var leave: (() -> Void)?
    GitWorktreeQueue.enter(repo.commonDir, handle: .init()) { _, done in leave = done }
    var result: GitWorktreeDiscard?
    repo.discardWorktree(path: path, mark: mark, gitHasWritten: false) { result = $0 }
    XCTAssertTrue(
      holds(for: 0.5) { result == nil && GitWorktreeCondition(ofWorktreeAt: path) == .intact })
    try XCTUnwrap(leave)()
    pumpMain(until: { result != nil }, timeout: 20)
    XCTAssertEqual(result, .discarded)
    XCTAssertFalse(FileManager.default.fileExists(atPath: path))
  }

  @MainActor
  func testTheNextTurnComesAfterTheWorktreeIsRemoved() throws {
    let fixture = try TempGitRepo()
    let repo = try fixture.open()
    let path = fixture.addWorktree("wt", branch: "topic")
    for index in 0..<200 { try fixture.write("file-\(index)", "", in: path + "/files") }
    repo.removeWorktree(
      path: path,
      unless: { (_: GitWorktreeQueue.Lease, verdict: @escaping (Never?) -> Void) in verdict(nil) },
      completion: { (_: GitWorktreeRemoval<Never>) in })
    var isLeft: Bool?
    GitWorktreeQueue.enter(repo.commonDir, handle: .init()) { _, leave in
      isLeft = FileManager.default.fileExists(atPath: path)
      leave()
    }
    pumpMain(until: { isLeft != nil }, timeout: 20)
    XCTAssertEqual(isLeft, false)
  }

  @MainActor
  func testWorktreesListingWaitsForExclusiveTurnAndMainWorktreeMatchesListing() throws {
    let fixture = try TempGitRepo()
    let repo = try fixture.open()
    let linkedPath = fixture.addWorktree("linked", branch: "topic")
    let linkedRepo = try XCTUnwrap(
      try gitResult { GitRepo.open(cwd: linkedPath, completion: $0) })

    let listed = try gitResult { repo.worktrees(completion: $0) }
    let mainPath = try XCTUnwrap(listed.first(where: \.isMain)?.path)
    XCTAssertEqual(repo.mainWorktree, mainPath)
    XCTAssertEqual(linkedRepo.mainWorktree, mainPath)

    var leave: (() -> Void)?
    GitWorktreeQueue.enter(repo.commonDir, handle: .init()) { _, done in leave = done }
    var fetched: [GitWorktree]?
    repo.worktrees { fetched = $0 }
    XCTAssertTrue(holds(for: 0.2) { fetched == nil }, "排他ターン中は worktree 一覧取得が待機する")
    try XCTUnwrap(leave)()
    pumpMain(until: { fetched != nil }, timeout: 10)
    XCTAssertEqual(fetched?.count, 2)
  }
}
