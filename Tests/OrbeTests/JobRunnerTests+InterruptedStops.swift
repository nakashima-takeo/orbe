import Darwin
import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

extension JobRunnerTests {
  func testProcessesLeftByAnInterruptedStopAreStoppedBeforeTheNextRunStarts() throws {
    try leaveAProcess("cancel") { try runner.cancel($0) }
    try leaveAProcess("timeout", ["timeoutSeconds": 60]) { _ in try pass(60, "時間の上限") }
    try leaveAProcess("idle", ["idleTimeoutSeconds": 10]) { _ in try pass(10, "無出力の上限") }
    try leaveAProcess("exit") { holder in
      let record = try groupRecord(try runningGroup(), of: holder)
      let exiting = mach_absolute_time()
      endShell("exit")
      pumpMain(until: { record.time.map { $0 > exiting } == true }, "シェルが終わった後に更新していない")
    }
    try leaveAProcess("quit") { _ in _ = runner.beginShutdown() }
  }

  func testProcessesLeftByACommandThatEndedAfterACrashAreStoppedBeforeTheNextRunStarts() throws {
    try leaveAProcess("crash", endsAfterCrash: true) { _ in clock.advance(by: 1) }
  }

  func testAWatchCommandLeftAfterItsTriggerIsGoneIsStoppedAtTheNextStart() throws {
    let steps = [Self.shell("a", "true")]
    let changes: [(String, (JobKey) throws -> Void)] = [
      ("deleted", { [self] in XCTAssertTrue(try runner.delete($0)) }),
      ("untriggered", { [self] in try register($0.id, steps: steps, in: $0.workspace) }),
      (
        "retyped",
        { [self] in
          try register(
            $0.id, ["triggers": [Self.event(["id": "w"])]], steps: steps, in: $0.workspace)
        }
      ),
      (
        "removed",
        { [self] in
          folders[$0.workspace] = nil
          runner.removeWorkspace($0.workspace)
        }
      ),
    ]
    for (name, change) in changes {
      let left = try leaveAWatchCommand(name, change)
      defer { kill(left, SIGKILL) }
      try reopenStoppingLeftovers()
      assertGone(left)
      XCTAssertEqual(try runner.store.openChecks(), [], name)
      runner.close()
    }
  }

  func testALeftoverCommandWhoseEndCannotBeSavedDoesNotDisableJobs() throws {
    let left = try leaveAWatchCommand("left") { XCTAssertTrue(try runner.delete($0)) }
    defer { kill(left, SIGKILL) }
    try reopenStoppingLeftovers {
      try execute(
        "CREATE TRIGGER full BEFORE DELETE ON open_checks BEGIN SELECT RAISE(ABORT, 'full'); END")
    }
    assertGone(left)
    XCTAssertEqual(try runner.store.openChecks().count, 1, "前提: 記録を消せていない")

    try execute("DROP TRIGGER full")
    try register("job", steps: [Self.shell("a", "true")])
    XCTAssertEqual(try ended(start("job")).status, .succeeded)
    XCTAssertEqual(try runner.store.openChecks(), [])
  }

  func testOldRunsThatCannotBeDeletedDoNotDisableJobs() throws {
    var old: UUID?
    let left = try leaveAWatchCommand("left") {
      XCTAssertTrue(try runner.delete($0))
      try register("job", steps: [Self.shell("a", "true")])
      old = try start("job")
      _ = try ended(XCTUnwrap(old))
    }
    defer { kill(left, SIGKILL) }
    let expired = try XCTUnwrap(old)
    try reopenStoppingLeftovers {
      try execute(
        """
        UPDATE runs SET job_number = NULL;
        CREATE TRIGGER full BEFORE DELETE ON runs BEGIN SELECT RAISE(ABORT, 'full'); END
        """)
    }
    XCTAssertNotNil(try runner.store.run(expired), "前提: 履歴を消せていない")

    let run = try start("job")
    try execute("DROP TRIGGER full")
    XCTAssertEqual(try ended(run).status, .succeeded)
    XCTAssertNil(try runner.store.run(expired))
  }

  private func leaveAWatchCommand(
    _ name: String, _ change: (JobKey) throws -> Void
  ) throws -> pid_t {
    openRunner(isTimed: true)
    let job = JobKey(workspace: UUID(), id: "job")
    folders[job.workspace] = path("")
    let script = "\(stubbornSleep(pidIn: name)); wait"
    try register(
      job.id, ["triggers": [watch(["shell": script])]], steps: [Self.shell("a", "true")],
      in: job.workspace)
    for file in [name, name + ".ready"] { awaitFile(file) }
    let leader = try XCTUnwrap(runner.store.openChecks().first?.processGroup)
    let left = try pid(in: name)

    try change(job)

    pumpMain(until: { reapIfExited(leader) }, "\(name): シェルが終わらない")
    try crash()
    XCTAssertEqual(kill(left, 0), 0, "\(name): 前提: 子が残っている")
    return left
  }

  private func endShell(_ name: String) {
    FileManager.default.createFile(atPath: path(name + ".go"), contents: nil)
  }

  private func leaveAProcess(
    _ name: String, _ fields: JobFields = [:], endsAfterCrash: Bool = false,
    _ act: (UUID) throws -> Void
  ) throws {
    openRunner(isTimed: true)
    let script =
      "\(stubbornSleep(pidIn: name)); "
      + "until [ -e '\(path(name + ".go"))' ]; do /bin/sleep 0.05; done"
    try register("holder", Self.port, steps: [Self.shell("a", script, fields)])
    try register("next", Self.port, steps: [checkingStep(pidIn: name)])
    let holder = try start("holder")
    for file in [name, name + ".ready"] { awaitFile(file) }
    let next = try start("next")
    let (leader, left) = (try runningGroup(), try pid(in: name))
    defer { kill(left, SIGKILL) }

    try act(holder)

    if endsAfterCrash {
      try crash()
      endShell(name)
    }
    pumpMain(until: { reapIfExited(leader) }, "\(name): シェルが終わらない")
    if !endsAfterCrash { try crash() }
    XCTAssertEqual(kill(left, 0), 0, "\(name): 前提: 子が残っている")

    try reopenStoppingLeftovers()

    XCTAssertEqual(try ended(next).result("a")?.output, "alone", name)
    XCTAssertEqual(try stored(holder).status, .cancelled, name)
    runner.close()
  }
}
