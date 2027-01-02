import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

extension JobRunnerTests {
  func openHangingRepository(isTimed: Bool = false) throws -> GitHangFixture {
    let fixture = try GitHangFixture()
    try fixture.installHook("post-checkout", body: fixture.waitingBody)
    folders[Self.workspace] = fixture.root
    openRunner(isTimed: isTimed)
    return fixture
  }

  func assertOnlyMain(
    in root: String, file: StaticString = #filePath, line: UInt = #line
  ) {
    let git = { GitRunner.shared.runSync($0, cwd: root).stdoutText }
    let worktrees = git(["worktree", "list", "--porcelain"])
    XCTAssertEqual(
      worktrees.components(separatedBy: "\n").filter { $0.hasPrefix("worktree ") }.count, 1,
      worktrees, file: file, line: line)
    XCTAssertEqual(git(["branch", "--format=%(refname:short)"]), "main\n", file: file, line: line)
  }

  func testCancellingWhileTheWorktreeIsMadeLeavesNothing() throws {
    let fixture = try openHangingRepository()
    try register(
      "job", Self.location(), steps: ["a", "b"].map { Self.shell($0, "touch '\(path("ran"))'") })
    let id = try start("job")
    XCTAssertTrue(fixture.pumpUntilHung())
    XCTAssertEqual(try worktree(of: id).state, .creating, "作る前に記録している")
    XCTAssertFalse(runner.isIdle)

    try runner.cancel(id)

    let run = try ended(id)
    XCTAssertEqual(run.status, .cancelled)
    XCTAssertEqual(run.steps.values.map(\.reason), ["stopped", "stopped"])
    XCTAssertNil(try runner.store.worktree(of: id))
    assertOnlyMain(in: fixture.root)
    XCTAssertFalse(exists("ran"))
  }

  func testCancellingTheCreationEndsTheRunBeforeTheNextInLineFinishes() throws {
    let fixture = try openHangingRepository()
    try register("job", Self.location(), steps: [Self.shell("a", "true")])
    let id = try start("job")
    XCTAssertTrue(fixture.pumpUntilHung())
    let created = try worktree(of: id)
    let path = created.path
    let branch = created.branch
    let repo = try XCTUnwrap(try gitResult { GitRepo.open(cwd: fixture.root, completion: $0) }.repo)
    var leave: (() -> Void)?
    var isRemoved: Bool?
    var isBranchRemoved: Bool?
    GitWorktreeQueue.enter(repo.worktreeQueueKey, handle: .init()) { _, done in
      isRemoved = !FileManager.default.fileExists(atPath: path)
      isBranchRemoved =
        !GitRunner.shared.runSync(
          ["rev-parse", "--verify", "--quiet", "refs/heads/\(branch)"], cwd: fixture.root
        ).isSuccess
      leave = done
    }
    defer { leave?() }
    XCTAssertNil(leave, "前提: 作成の後ろに並んでいる")

    try runner.cancel(id)

    XCTAssertEqual(try ended(id).status, .cancelled)
    XCTAssertEqual(isRemoved, true)
    XCTAssertEqual(isBranchRemoved, true)
    XCTAssertNil(try runner.store.worktree(of: id))
    assertOnlyMain(in: fixture.root)
  }

  func testQuittingWaitsForTheHalfMadeWorktreeToBeRemoved() throws {
    let fixture = try openHangingRepository()
    try register("job", Self.location(), steps: [Self.shell("a", "true")])
    let id = try start("job")
    XCTAssertTrue(fixture.pumpUntilHung())

    let shutdown = try XCTUnwrap(runner.beginShutdown())
    var isDone = false
    Task {
      await shutdown.value
      isDone = true
    }
    pumpMain(until: { isDone }, timeout: 20)

    XCTAssertEqual(try stored(id).status, .cancelled)
    assertOnlyMain(in: fixture.root)
  }

  func testAHalfMadeWorktreeIsRemovedAtTheNextLaunch() throws {
    let repo = try openRepository()
    let gate = try CommandGate()
    try register("job", Self.location(), steps: [Self.shell("a", gate.wait)])
    for isIntact in [true, false] {
      let id = try start("job")
      pumpMain(until: { runner.runs[id]?.directory != nil })
      let path = try worktree(of: id).path
      try execute(
        "UPDATE runs SET worktree_state = 'creating', directory = NULL WHERE id = '\(id)'")
      if !isIntact {
        let gitDir = try XCTUnwrap(GitWorktreeOperationProbe.gitDir(worktreeAt: path))
        try "initializing".write(toFile: gitDir + "/locked", atomically: true, encoding: .utf8)
      }
      runner.close()
      openRunner()

      let run = try ended(id)
      XCTAssertEqual(run.status, .cancelled)
      pumpMain(until: { (try? runner.store.worktree(of: id)) == .some(nil) }, timeout: 20)
      assertOnlyMain(in: repo.root)
      XCTAssertFalse(FileManager.default.fileExists(atPath: path))
    }
  }

  func testAWorktreeThatCannotBeRecordedIsNotMade() throws {
    let repo = try openRepository()
    try register("job", Self.location(), steps: [Self.shell("a", "true")])
    try execute(
      "CREATE TRIGGER creating BEFORE UPDATE OF worktree_state ON runs"
        + " BEGIN SELECT RAISE(ABORT, 'full'); END")
    let run = try ended(start("job"))
    XCTAssertEqual(run.status, .failed)
    XCTAssertTrue(
      run.steps["a"]?.reason?.hasPrefix("could not record the worktree: ") == true,
      run.steps["a"]?.reason ?? "")
    assertOnlyMain(in: repo.root)
  }

  func testStepsWaitUntilTheFinishedWorktreeIsSaved() throws {
    let fixture = try openHangingRepository(isTimed: true)
    try register("job", Self.location(), steps: [Self.shell("a", "touch '\(path("ran"))'")])
    let id = try start("job")
    XCTAssertTrue(fixture.pumpUntilHung())
    try blockSaving()
    fixture.release()
    pumpMain(until: { runner.isUnsaved }, timeout: 20)
    XCTAssertTrue(holds(for: 0.3) { !exists("ran") })

    try unblockSaving()
    clock.advance(by: JobRunner.saveRetryInterval)
    XCTAssertEqual(try settledWorktree(of: id).state, .removed)
    XCTAssertTrue(exists("ran"))
    assertOnlyMain(in: fixture.root)
  }

  func testAHalfRemovedWorktreeIsRemovedAtTheNextLaunch() throws {
    let repo = try openRepository()
    try register("job", Self.location("keep"), steps: [Self.shell("a", "true")])
    let ways: [(String) throws -> Void] = [
      { _ in },
      { try FileManager.default.removeItem(atPath: $0 + "/.git") },
      { try FileManager.default.removeItem(atPath: $0) },
      {
        try FileManager.default.removeItem(atPath: $0 + "/.git")
        XCTAssertTrue(repo.git(["worktree", "prune"]).isSuccess)
      },
    ]
    for breakWorktree in ways {
      let id = try start("job")
      let kept = try settledWorktree(of: id)
      try execute(
        """
        UPDATE runs SET worktree_state = 'removing',
          definition_json = replace(definition_json, '"keep"', '"removeOnSuccess"')
        """)
      try breakWorktree(kept.path)
      runner.close()
      openRunner()
      let removed = try settledWorktree(of: id)
      XCTAssertEqual(removed.state, .removed, removed.note ?? "")
      XCTAssertFalse(FileManager.default.fileExists(atPath: kept.path))
      assertOnlyMain(in: repo.root)
    }
  }

  func testAWorktreeIsNotRemovedUntilItsRemovalIsRecorded() throws {
    let repo = try TempGitRepo()
    folders[Self.workspace] = repo.root
    openRunner(isTimed: true)
    let gate = try CommandGate()
    try register("job", Self.location(), steps: [Self.shell("a", gate.wait)])
    let id = try start("job")
    pumpMain(until: { runner.runs[id]?.directory != nil }, timeout: 20)
    try execute(
      "CREATE TRIGGER removing BEFORE UPDATE OF worktree_state ON runs"
        + " WHEN NEW.worktree_state = 'removing' BEGIN SELECT RAISE(ABORT, 'full'); END")
    try gate.open()
    pumpMain(until: { runner.cancelReclaimRetry != nil }, timeout: 20)
    let ready = try worktree(of: id)
    XCTAssertEqual(ready.state, .ready)
    XCTAssertEqual(GitWorktreeCondition(ofWorktreeAt: ready.path), .intact)

    try execute("DROP TRIGGER removing")
    clock.advance(by: JobRunner.saveRetryInterval)
    assertRemoved(try settledWorktree(of: id), from: repo)
  }

  func testAFolderThatCannotBeRemovedIsKeptWithTheReason() throws {
    let repo = try openRepository()
    try repo.write(".git/info/exclude", "locked\n")
    try register(
      "job", Self.location(),
      steps: [Self.shell("a", "mkdir locked; touch locked/x; chmod 555 locked")])
    let kept = try settledWorktree(of: start("job"))
    defer { chmod(kept.path + "/locked", 0o755) }
    XCTAssertEqual(kept.state, .kept)
    let reason = kept.reason ?? ""
    XCTAssertTrue(reason.hasPrefix("could not remove \(kept.path): "), reason)
    XCTAssertTrue(reason.contains("Permission denied"), reason)
  }

  func testAWorktreeIsKeptWhenItsRepositoryIsGone() throws {
    let repo = try openRepository()
    let gate = try CommandGate()
    try register("job", Self.location("removeAlways"), steps: [Self.shell("a", gate.wait)])
    let id = try start("job")
    pumpMain(until: { runner.runs[id]?.directory != nil }, timeout: 20)
    try FileManager.default.moveItem(atPath: repo.dir.path, toPath: repo.dir.path + "-moved")
    try gate.open()
    let worktree = try settledWorktree(of: id)
    XCTAssertEqual(worktree.state, .kept)
    XCTAssertEqual(worktree.reason, "could not open the repository \(worktree.repository)")
    XCTAssertTrue(FileManager.default.fileExists(atPath: worktree.path))
  }

  func testManyJobsOfOneRepositoryMakeAndRemoveWorktreesTogether() throws {
    let repo = try openRepository()
    let jobs = (0..<8).map { "job\($0)" }
    for job in jobs {
      try register(job, Self.location(), steps: [Self.shell("a", "echo x > x; rm x")])
    }
    let runs = try jobs.map { try start($0) }
    let git = try XCTUnwrap(try gitResult { GitRepo.open(cwd: repo.root, completion: $0) }.repo)
    var removed = 0
    for path in (0..<4).map({ path("other-\($0)") }) {
      git.addWorktree(path: path, base: "HEAD", newBranch: nil, mainWorktree: repo.root) {
        XCTAssertNil($0)
        git.removeWorktree(
          path: path,
          unless: { (_: GitWorktreeQueue.Lease, verdict: @escaping (Never?) -> Void) in verdict(nil)
          },
          completion: { if case .removed = $0 { removed += 1 } })
      }
    }
    for run in runs {
      assertRemoved(try settledWorktree(of: run), from: repo)
      XCTAssertEqual(try stored(run).status, .succeeded)
    }
    pumpMain(until: { removed == 4 }, timeout: 20)
    XCTAssertEqual(repo.git(["branch", "--format=%(refname:short)"]).stdoutText, "main\n")
  }

  func testAWorktreeWithAProcessPossiblyLeftRunningIsKept() throws {
    folders[Self.workspace] = try TempGitRepo().root
    openRunner(isTimed: true)
    let gate = try CommandGate()
    try register("job", Self.location("removeAlways"), steps: [anonymousStep(gate, pidIn: "pid")])
    let id = try start("job")
    awaitFile("pid")
    let group = try runningGroup()
    defer { kill(group, SIGKILL) }
    runner.close()
    try groupRecord(group, of: id).update(to: 0)

    openRunner()

    let worktree = try settledWorktree(of: id)
    XCTAssertEqual(worktree.state, .kept)
    XCTAssertEqual(worktree.reason, "process group \(group) may still be running")
    XCTAssertTrue(FileManager.default.fileExists(atPath: worktree.path))
  }

  func testATabOpenedWhileTheRemovalWaitsKeepsTheWorktree() throws {
    let repo = try openRepository()
    let gate = try CommandGate()
    try register("job", Self.location("removeAlways"), steps: [Self.shell("a", gate.wait)])
    let id = try start("job")
    pumpMain(until: { runner.runs[id]?.directory != nil }, timeout: 20)
    let path = try worktree(of: id).path
    let queueKey = try XCTUnwrap(
      try gitResult { GitRepo.open(cwd: repo.root, completion: $0) }.repo
    )
    .worktreeQueueKey
    var leave: (() -> Void)?
    GitWorktreeQueue.enter(queueKey, handle: .init()) { _, done in leave = done }
    try gate.open()
    _ = try ended(id)
    XCTAssertTrue(holds(for: 0.5) { (try? worktree(of: id))?.state == .ready })
    windowUsage = WorktreeUsage(
      tabs: [WorktreeTabSnapshot(cwd: path, title: "", agentState: nil, isActive: false)])
    leave?()
    let settled = try settledWorktree(of: id)
    XCTAssertEqual(settled.state, .kept)
    XCTAssertEqual(settled.reason, "a tab is open in it: \(path)")
  }

  func testFoldersUsedByJobsAreReportedUntilTheWorktreeIsSettled() throws {
    _ = try openRepository()
    let gate = try CommandGate()
    try register("job", Self.location("keep"), steps: [Self.shell("a", gate.wait)])
    let id = try start("job")
    pumpMain(until: { runner.runs[id]?.directory != nil }, timeout: 20)
    let path = try worktree(of: id).path
    XCTAssertEqual(Set(runner.foldersInUse()), [path])
    XCTAssertEqual(runner.foldersInUse(except: id), [])
    try gate.open()
    _ = try settledWorktree(of: id)
    XCTAssertEqual(runner.foldersInUse(), [])
  }

  func testDeletingAJobSettlesItsWorktreeFirst() throws {
    let repo = try openRepository()
    try register("kept", Self.location("keep"), steps: [Self.shell("a", "true")])
    let kept = try settledWorktree(of: start("kept"))
    let gate = try CommandGate()
    try register("removed", Self.location("removeAlways"), steps: [Self.shell("a", gate.wait)])
    let id = try start("removed")
    pumpMain(until: { runner.runs[id]?.directory != nil }, timeout: 20)
    let removed = try worktree(of: id)

    XCTAssertTrue(try runner.delete(JobStoreTests.key("removed")))
    XCTAssertTrue(try runner.delete(JobStoreTests.key("kept")))

    pumpMain(until: { (try? runner.store.run(id)) == .some(nil) }, timeout: 20, "履歴が残っている")
    XCTAssertFalse(FileManager.default.fileExists(atPath: removed.path))
    XCTAssertFalse(hasBranch(removed.branch, in: repo))
    XCTAssertEqual(GitWorktreeCondition(ofWorktreeAt: kept.path), .intact)
    XCTAssertTrue(hasBranch(kept.branch, in: repo))
  }

  func testAgentStepsWorkInTheWorktree() throws {
    try HarnessEngineTestSupport.stageBundledOrbeMcp()
    let repo = try openRepository()
    try register(
      "job", Self.location(),
      steps: [
        Self.agent("a", "!session-info"),
        Self.agent("b", "!session-info", ["continueFrom": "a", "dependsOn": ["a"]]),
      ])
    let id = try start("job")
    let worktree = try settledWorktree(of: id)
    let run = try stored(id)
    XCTAssertEqual(run.status, .succeeded, "\(run.steps)")
    for step in ["a", "b"] {
      guard case .object(let session) = run.result(step)?.json else {
        return XCTFail("会話の情報が無い: \(run.steps)")
      }
      XCTAssertEqual(session["cwd"], .string(worktree.path))
    }
    XCTAssertEqual(run.result("a")?.conversation, run.result("b")?.conversation)
    assertRemoved(worktree, from: repo)
  }

  func testAnAgentLeftInAWorktreeIsStoppedBeforeTheWorktreeIsRemoved() throws {
    try HarnessEngineTestSupport.stageBundledOrbeMcp()
    let repo = try openRepository()
    try register("job", Self.location("removeAlways"), steps: [Self.agent("a", "!hang")])
    let id = try start("job")
    let agent = try XCTUnwrap(conversation().rootSession.connection).process.pid
    let record = try groupRecord(agent, of: id)
    pumpMain(until: { record.exists }, "記録を、実行のフォルダに作らない")
    try crash()

    openRunner()

    assertGone(agent)
    assertRemoved(try settledWorktree(of: id), from: repo)
    XCTAssertEqual(try stored(id).status, .cancelled)
  }
}
