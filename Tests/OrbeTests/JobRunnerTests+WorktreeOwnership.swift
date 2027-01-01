import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

extension JobRunnerTests {
  private enum Rival: CaseIterable {
    case branch
    case folder
    case worktree

    func make(for worktree: JobWorktree, in repo: TempGitRepo) throws {
      switch self {
      case .branch: XCTAssertTrue(repo.git(["branch", worktree.branch]).isSuccess)
      case .folder: try repo.write("mine.txt", "mine\n", in: worktree.path)
      case .worktree:
        XCTAssertTrue(repo.git(["worktree", "add", "-q", "--detach", worktree.path]).isSuccess)
      }
    }

    func note(for worktree: JobWorktree) -> String {
      let left = self == .branch ? "branch \(worktree.branch)" : worktree.path
      return "\(left) is left: it is not known to have been made by this run"
    }
  }

  private func assertOnly(
    _ rival: Rival, isLeftOf worktree: JobWorktree, in repo: TempGitRepo,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    let path = worktree.path
    XCTAssertEqual(hasBranch(worktree.branch, in: repo), rival == .branch, file: file, line: line)
    switch rival {
    case .branch:
      XCTAssertFalse(FileManager.default.fileExists(atPath: path), file: file, line: line)
    case .folder:
      XCTAssertEqual(
        try? FileManager.default.contentsOfDirectory(atPath: path), ["mine.txt"], file: file,
        line: line)
    case .worktree:
      XCTAssertEqual(GitWorktreeCondition(ofWorktreeAt: path), .intact, file: file, line: line)
    }
  }

  private func replace(_ worktree: JobWorktree, with rival: Rival, in repo: TempGitRepo) throws {
    XCTAssertTrue(repo.git(["worktree", "remove", "--force", worktree.path]).isSuccess)
    XCTAssertTrue(repo.git(["branch", "-q", "-D", worktree.branch]).isSuccess)
    try rival.make(for: worktree, in: repo)
  }

  func occupyQueue(of repo: TempGitRepo) throws -> () -> Void {
    var leave: (() -> Void)?
    GitWorktreeQueue.enter(try repo.open().worktreeQueueKey, handle: .init()) { _, done in
      leave = done
    }
    return try XCTUnwrap(leave)
  }

  func testThingsMadeWhileTheCreationWaitsAreNotTaken() throws {
    let repo = try openRepository()
    try register("job", Self.location("removeAlways"), steps: [Self.shell("a", "echo x > x")])
    for rival in Rival.allCases {
      let leave = try occupyQueue(of: repo)
      let id = try start("job")
      pumpMain(until: { (try? runner.store.worktree(of: id))?.state == .creating }, timeout: 20)
      let worktree = try worktree(of: id)
      try rival.make(for: worktree, in: repo)
      leave()

      let run = try ended(id)
      XCTAssertEqual(run.status, .failed)
      let reason = run.steps["a"]?.reason ?? ""
      XCTAssertTrue(reason.hasPrefix("could not create the worktree: "), reason)
      XCTAssertTrue(reason.hasSuffix("; " + rival.note(for: worktree)), reason)
      assertOnly(rival, isLeftOf: worktree, in: repo)
    }
  }

  func testCancellingWhileTheCreationWaitsEndsTheRunAtOnce() throws {
    let repo = try openRepository()
    let leave = try occupyQueue(of: repo)
    try register("job", Self.location(), steps: [Self.shell("a", "true")])
    let id = try start("job")
    pumpMain(until: { (try? runner.store.worktree(of: id))?.state == .creating }, timeout: 20)
    try runner.cancel(id)
    XCTAssertEqual(try ended(id).status, .cancelled)
    XCTAssertNil(try runner.store.worktree(of: id))
    leave()
    assertOnlyMain(in: repo.root)
  }

  func testThingsMadeBeforeTheNextLaunchAreNotTaken() throws {
    let repo = try openRepository()
    let gate = try CommandGate()
    try register("job", Self.location("removeAlways"), steps: [Self.shell("a", gate.wait)])
    for state in ["creating", "ready", "removing"] {
      for rival in Rival.allCases {
        let id = try start("job")
        pumpMain(until: { runner.runs[id]?.directory != nil }, timeout: 20)
        let worktree = try worktree(of: id)
        try replace(worktree, with: rival, in: repo)
        let directory = state == "creating" ? "NULL" : "directory"
        try execute(
          "UPDATE runs SET worktree_state = '\(state)', directory = \(directory)"
            + " WHERE id = '\(id)'")
        runner.close()
        openRunner()

        let settled = try settledWorktree(of: id)
        XCTAssertEqual(settled.state, .removed, "\(state) \(rival)")
        XCTAssertEqual(settled.reason, rival.note(for: worktree), "\(state) \(rival)")
        assertOnly(rival, isLeftOf: worktree, in: repo)
      }
    }
  }

  func testThingsMadeWhileTheRemovalWaitsAreNotTaken() throws {
    let repo = try openRepository()
    for (index, rival) in Rival.allCases.enumerated() {
      let gate = try CommandGate("gate-\(index)")
      try register("job", Self.location("removeAlways"), steps: [Self.shell("a", gate.wait)])
      let id = try start("job")
      pumpMain(until: { runner.runs[id]?.directory != nil }, timeout: 20)
      let worktree = try worktree(of: id)
      let leave = try occupyQueue(of: repo)
      try gate.open()
      _ = try ended(id)
      XCTAssertTrue(holds(for: 0.5) { (try? self.worktree(of: id))?.state == .ready })
      try replace(worktree, with: rival, in: repo)
      leave()

      let settled = try settledWorktree(of: id)
      XCTAssertEqual(settled.state, .removed)
      XCTAssertEqual(settled.reason, rival.note(for: worktree))
      assertOnly(rival, isLeftOf: worktree, in: repo)
    }
  }

  func testAWorktreeMadeInPlaceOfTheKeptOneIsNotReused() throws {
    let repo = try openRepository()
    try register("job", Self.location(), steps: [Self.shell("a", "false")])
    let id = try start("job")
    let kept = try settledWorktree(of: id)
    try replace(kept, with: .worktree, in: repo)

    for operation in [
      { _ = try self.runner.rerun(id) },
      { _ = try self.runner.forceSucceed(StepAddress(run: id, step: "a")) },
    ] {
      XCTAssertThrowsError(try operation()) {
        XCTAssertEqual(
          ($0 as? JobOperationError)?.reason,
          "the worktree of the run no longer exists; start a new run")
      }
    }
    assertOnly(.worktree, isLeftOf: kept, in: repo)
  }

  func testAFailedHookIsNamedInTheReason() throws {
    let fixture = try GitHangFixture()
    folders[Self.workspace] = fixture.root
    openRunner()
    try register("job", Self.location(), steps: [Self.shell("a", "true")])
    let failure = "could not create the worktree: the post-checkout hook failed with exit code"
    for (body, reason) in [
      ("echo x > untracked\nexit 3", "\(failure) 3"), ("echo why\nexit 4", "\(failure) 4: why"),
    ] {
      try fixture.installHook("post-checkout", body: body)
      let id = try start("job")
      XCTAssertEqual(try ended(id).steps["a"]?.reason, reason)
      XCTAssertNil(try runner.store.worktree(of: id))
      assertOnlyMain(in: fixture.root)
    }
  }

  func testFailedHookAndMissingFolderDiscardWithinTheExclusiveTurn() throws {
    let hookFixture = try GitHangFixture()
    try hookFixture.installHook(
      "post-checkout", body: hookFixture.waitingBody + "\necho why >&2\nexit 4")
    try assertCreationFailureDiscardsInExclusiveTurn(
      fixture: hookFixture, workspace: hookFixture.root,
      expectedReason:
        "could not create the worktree: the post-checkout hook failed with exit code 4: why")

    runner.close()
    let subFixture = try GitHangFixture()
    try subFixture.installHook("post-checkout", body: subFixture.waitingBody)
    let subDir = (subFixture.root as NSString).appendingPathComponent("sub")
    try FileManager.default.createDirectory(atPath: subDir, withIntermediateDirectories: true)
    let head = subFixture.git(["rev-parse", "HEAD"]).stdoutText
      .trimmingCharacters(in: .whitespacesAndNewlines)
    try assertCreationFailureDiscardsInExclusiveTurn(
      fixture: subFixture, workspace: subDir,
      expectedReason: "commit \(head) has no folder \"sub\"")
  }

  private func assertCreationFailureDiscardsInExclusiveTurn(
    fixture: GitHangFixture, workspace: String, expectedReason: String
  ) throws {
    folders[Self.workspace] = workspace
    openRunner()
    try register("job", Self.location(), steps: [Self.shell("a", "true")])
    let run = try start("job")
    XCTAssertTrue(fixture.pumpUntilHung())
    let created = try worktree(of: run)
    let repo = try XCTUnwrap(try gitResult { GitRepo.open(cwd: fixture.root, completion: $0) }.repo)
    var nextLeave: (() -> Void)?
    var cleanBeforeNext: (folderMissing: Bool, branchMissing: Bool)?
    GitWorktreeQueue.enter(repo.worktreeQueueKey) { _, leave in
      cleanBeforeNext = (
        !FileManager.default.fileExists(atPath: created.path),
        !fixture.git(["rev-parse", "--verify", "--quiet", "refs/heads/\(created.branch)"]).isSuccess
      )
      nextLeave = leave
    }
    defer { nextLeave?() }
    XCTAssertNil(nextLeave, "前提: 作成ターンの後ろに並んでいる")
    fixture.release()
    XCTAssertEqual(try ended(run).steps["a"]?.reason, expectedReason)
    pumpMain(until: { cleanBeforeNext != nil }, timeout: 20)
    XCTAssertEqual(cleanBeforeNext?.folderMissing, true, "排他ターン解放前に worktree が破棄される")
    XCTAssertEqual(cleanBeforeNext?.branchMissing, true, "排他ターン解放前にブランチが破棄される")
    assertOnlyMain(in: fixture.root)
  }
}
