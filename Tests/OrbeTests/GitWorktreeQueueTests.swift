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
    XCTAssertEqual(turns.leased["cancelled"], false, "待機中キャンセルでは Lease を渡さない")
    turns.leave("cancelled")
    XCTAssertEqual(turns.begun, ["a", "cancelled"], "まだ a の番")
    turns.leave("a")
    XCTAssertEqual(turns.begun, ["a", "cancelled", "b"])
    turns.enter("already cancelled", handle: handle)
    XCTAssertEqual(turns.begun.last, "already cancelled")
    XCTAssertEqual(turns.leased["already cancelled"], false, "事前キャンセルでは Lease を渡さない")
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

  func testReadCancellationYieldsNilLeaseAndOtherRepositoriesDoNotWait() {
    let turns = Turns()
    let preCancelled = GitRunner.Handle()
    preCancelled.cancel()
    turns.read("pre", handle: preCancelled)
    XCTAssertEqual(turns.begun, ["pre"])
    XCTAssertEqual(turns.leased["pre"], false, "事前キャンセル済みの読取には Lease を渡さない")

    turns.enter("w1")
    turns.read("other", "/other/.git")
    XCTAssertEqual(turns.begun, ["pre", "w1", "other"], "別リポジトリの読取は他リポジトリの書込を待たない")
    XCTAssertEqual(turns.leased["other"], true)

    let waitingRead = GitRunner.Handle()
    turns.read("r-cancelled", handle: waitingRead)
    turns.enter("w2")
    XCTAssertEqual(turns.begun, ["pre", "w1", "other"])

    waitingRead.cancel()
    nextTurn()
    XCTAssertEqual(turns.begun, ["pre", "w1", "other", "r-cancelled"], "待機中の読取キャンセルは即離脱する")
    XCTAssertEqual(turns.leased["r-cancelled"], false)
    turns.leave("r-cancelled")
    XCTAssertEqual(turns.begun, ["pre", "w1", "other", "r-cancelled"], "実行中の書込は維持される")

    turns.leave("w1")
    XCTAssertEqual(turns.begun, ["pre", "w1", "other", "r-cancelled", "w2"])
    XCTAssertEqual(turns.leased["w2"], true)
    turns.leave("w2")
    turns.leave("other")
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
  func testWorktreesListingWaitsForExclusiveTurnAndCancellingReturnsAtOnce() throws {
    let fixture = try TempGitRepo()
    let repo = try fixture.open()
    _ = fixture.addWorktree("linked", branch: "topic")

    var leave: (() -> Void)?
    GitWorktreeQueue.enter(repo.commonDir, handle: .init()) { _, done in leave = done }
    var fetched: [GitWorktree]?
    repo.worktrees { fetched = $0 }
    let cancelledHandle = GitRunner.Handle()
    var cancelled: [GitWorktree]?
    repo.worktrees(handle: cancelledHandle) { cancelled = $0 }
    XCTAssertTrue(holds(for: 0.2) { fetched == nil && cancelled == nil }, "排他ターン中は一覧取得が待機する")

    cancelledHandle.cancel()
    pumpMain(until: { cancelled != nil }, timeout: 10, "待機中キャンセルは排他ターン解放を待たず返る")
    XCTAssertEqual(cancelled, [])
    XCTAssertNil(fetched, "他の一覧取得は引き続き排他ターンを待つ")

    try XCTUnwrap(leave)()
    pumpMain(until: { fetched != nil }, timeout: 10)
    XCTAssertEqual(fetched?.count, 2)
  }

  @MainActor
  func testLostWorktreeFindingsWaitForExclusiveTurn() throws {
    let fixture = try TempGitRepo()
    try fixture.addSubmodule("lib")
    let path = fixture.addWorktree("wt", branch: "topic")
    let identity = ["-c", "user.email=t@example.com", "-c", "user.name=t"]
    XCTAssertTrue(
      fixture.git(
        ["-c", "protocol.file.allow=always", "submodule", "update", "--init", "-q"], in: path
      ).isSuccess)
    XCTAssertTrue(
      fixture.git(identity + ["commit", "-q", "--allow-empty", "-m", "sub"], in: path + "/lib")
        .isSuccess)
    XCTAssertTrue(fixture.git(["checkout", "-q", "--detach"], in: path).isSuccess)
    XCTAssertTrue(
      fixture.git(["commit", "-q", "--allow-empty", "-m", "orphan"], in: path).isSuccess)
    try FileManager.default.removeItem(atPath: path)

    let repo = try fixture.open()
    var leave: (() -> Void)?
    GitWorktreeQueue.enter(repo.commonDir, handle: .init()) { _, done in leave = done }
    var unreferenced: Int?
    var submodule: Int?
    repo.unreferencedCommitCount(at: path) { unreferenced = $0 }
    repo.unpushedSubmoduleCommitCount(at: path) { submodule = $0 }
    XCTAssertTrue(
      holds(for: 0.2) { unreferenced == nil && submodule == nil },
      "排他ターン中は欠損 worktree の管理フォルダ走査が待機する")

    try XCTUnwrap(leave)()
    pumpMain(until: { unreferenced != nil && submodule != nil }, timeout: 10)
    XCTAssertEqual(unreferenced, 1)
    XCTAssertEqual(submodule, 1)
  }

  @MainActor
  func testMainWorktreeMatchesListingAcrossRepositoryLayouts() throws {
    let fixture = try TempGitRepo()
    try fixture.addSubmodule("lib")
    let repo = try fixture.open()
    let linkedPath = fixture.addWorktree("linked", branch: "topic")
    let linkedRepo = try XCTUnwrap(try gitResult { GitRepo.open(cwd: linkedPath, completion: $0) })
    let barePath = fixture.addOrigin()
    let bareRepo = try XCTUnwrap(
      try gitResult { GitRepo.open(mainWorktree: barePath, completion: $0) })
    let bareLinkedPath = fixture.dir.appendingPathComponent("bare-wt").path
    XCTAssertTrue(
      fixture.git(["worktree", "add", "-q", bareLinkedPath, "main"], in: barePath).isSuccess)
    let bareLinkedRepo = try XCTUnwrap(
      try gitResult { GitRepo.open(cwd: bareLinkedPath, completion: $0) })

    let bareDotParent = fixture.dir.appendingPathComponent("bare-dotgit").path
    let bareDotGit = (bareDotParent as NSString).appendingPathComponent(".git")
    try FileManager.default.createDirectory(
      atPath: bareDotParent, withIntermediateDirectories: true)
    XCTAssertTrue(fixture.git(["init", "-q", "--bare", bareDotGit]).isSuccess)
    let bareDotRepo = try XCTUnwrap(
      try gitResult { GitRepo.open(mainWorktree: bareDotParent, completion: $0) })

    let sepWork = fixture.dir.appendingPathComponent("sep-work").path
    let sepGitDir = fixture.dir.appendingPathComponent("sep-gitdir").path
    XCTAssertTrue(
      fixture.git(["init", "-q", "-b", "main", "--separate-git-dir=\(sepGitDir)", sepWork])
        .isSuccess)
    XCTAssertTrue(
      fixture.git(
        [
          "-c", "user.email=t@example.com", "-c", "user.name=t", "commit", "-q", "--allow-empty",
          "-m", "init",
        ], in: sepWork
      ).isSuccess)
    let sepRepo = try XCTUnwrap(try gitResult { GitRepo.open(cwd: sepWork, completion: $0) })
    let sepLinked = fixture.dir.appendingPathComponent("sep-linked").path
    XCTAssertTrue(
      fixture.git(["worktree", "add", "-q", "-b", "side", sepLinked], in: sepWork).isSuccess)
    let sepLinkedRepo = try XCTUnwrap(
      try gitResult { GitRepo.open(cwd: sepLinked, completion: $0) })
    let subRepo = try XCTUnwrap(
      try gitResult { GitRepo.open(cwd: fixture.root + "/lib", completion: $0) })

    for (label, candidate) in [
      ("通常", repo), ("linked", linkedRepo), ("bare", bareRepo), ("bare-linked", bareLinkedRepo),
      ("末尾 .git bare", bareDotRepo), ("separate-git-dir", sepRepo),
      ("separate-git-dir linked", sepLinkedRepo), ("submodule", subRepo),
    ] {
      try assertMainWorktreeMatchesListing(of: candidate, label: label)
    }
  }

  @MainActor
  private func assertMainWorktreeMatchesListing(
    of repo: GitRepo, label: String, file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let listed = try gitResult(file: file, line: line) { repo.worktrees(completion: $0) }
    let expected = try XCTUnwrap(listed.first(where: \.isMain)?.path, label, file: file, line: line)
    XCTAssertEqual(repo.mainWorktree, expected, label, file: file, line: line)
    let reopened = try gitResult(file: file, line: line) {
      GitRepo.open(mainWorktree: repo.mainWorktree, completion: $0)
    }
    XCTAssertNotNil(reopened, "\(label): mainWorktree から開き直せる", file: file, line: line)
  }
}
