import Darwin
import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

extension JobRunnerTests {
  static let port: JobFields = ["resources": ["port"]]

  func runningGroup() throws -> pid_t {
    try XCTUnwrap(runner.store.openAttempts().first?.processGroups.first)
  }

  func groupRecord(_ group: pid_t, of run: UUID) throws -> ProcessGroupRecord {
    JobRunFolders(base: try jobsFolder().appendingPathComponent("runs")).groupRecord(group, of: run)
  }

  func anonymousStep(_ gate: CommandGate, pidIn name: String) throws -> JobFields {
    let script = path("script-\(name)")
    try "trap '' TERM; \(record("$$", in: name)); \(gate.wait)\n"
      .write(toFile: script, atomically: true, encoding: .utf8)
    return Self.shell("a", "exec /usr/bin/env -i /bin/bash '\(script)'")
  }

  private func stubbornAgent(_ gate: CommandGate, pidIn name: String) -> String {
    "(trap '' TERM; exec '\(HarnessTestSupport.fakeACPPath)' --dump-env '\(path("ready"))'"
      + " < '\(gate.path)') & \(record("$!", in: name))"
  }

  func stubbornSleep(pidIn name: String) -> String {
    "(trap '' TERM; touch '\(path(name + ".ready"))'; exec /bin/sleep 120) & "
      + record("$!", in: name)
  }

  func checkingStep(pidIn name: String) -> JobFields {
    Self.shell("a", "kill -0 $(cat '\(path(name))') 2>/dev/null && echo together || echo alone")
  }

  @discardableResult
  func reopenStoppingLeftovers(_ act: () throws -> Void = {}) throws -> ManualClock {
    let restarted = ManualClock()
    launchRunner(clock: restarted.makeTimers().clock)
    pumpMain(until: { restarted.readings > 0 }, "残ったプロセスが終わるのを待ち始めない")
    try act()
    restarted.advance(by: JobCommand.grace.kill * 1.1)
    awaitReady()
    return restarted
  }

  func testQuittingStopsRunningRunsAndWaitingRunsContinueAtTheNextStart() throws {
    var now = JobStoreTests.base
    openRunner { now }
    let gate = try CommandGate()
    let queue: JobFields = ["concurrency": ["kind": "queue"]]
    try register("job", queue, steps: [Self.shell("a", "\(record("$$", in: "pid")); \(gate.wait)")])
    try register(
      "late", queue.merging(["waitTimeoutSeconds": 60]) { $1 }, steps: [Self.shell("a", gate.wait)])
    try register(
      "held", steps: [Self.shell("a", "true"), Self.shell("b", "true", ["dependsOn": ["a"]])])
    try register(
      "retry", steps: [Self.shell("a", "exit 1", ["retry": ["count": 1, "delaySeconds": 3600]])])
    try register("new", steps: [Self.shell("a", "true")])
    let (running, waiting) = (try start("job"), try start("job"))
    let (_, late) = (try start("late"), try start("late"))
    let (held, retry) = (try start("held"), try start("retry"))
    try runner.hold(StepAddress(run: held, step: "b"))
    awaitFile("pid")
    pumpMain(
      until: {
        (try? stored(held).status) == .held && (try? attempts(retry).first?.end) != nil
      }, "前提: 保留と、再試行までの間")

    let stopping = runner.beginShutdown()

    XCTAssertThrowsError(try start("new"), "終了を始めたら、新しく動かさない")
    let command = try pid(in: "pid")
    var isRunningAfterStop: Bool?
    Task {
      await stopping?.value
      isRunningAfterStop = kill(command, 0) == 0
    }
    pumpMain(until: { isRunningAfterStop != nil }, "止まったことが届かない")
    XCTAssertEqual(isRunningAfterStop, false, "止まる前に、止まったことにしている")
    XCTAssertEqual(
      try [running, waiting, held, retry].map { try stored($0).status },
      [.cancelled, .queued, .held, .cancelled])

    runner.close()
    try gate.open()
    now += 120
    openRunner { now }

    XCTAssertEqual(try ended(waiting).status, .succeeded)
    XCTAssertEqual(try ended(late).status, .failed)
    XCTAssertEqual(try attempts(late), [], "コマンドは動いていない")
    XCTAssertEqual(try stored(held).status, .held)
    XCTAssertEqual(
      try [running, waiting, late, held].map { try stored($0).isCarriedOver },
      [false, true, true, true])

    try runner.release(StepAddress(run: held, step: "b"))
    XCTAssertEqual(try ended(held).status, .succeeded)
  }

  func testALeftoverProcessIsStoppedBeforeTheNextRunStarts() throws {
    openRunner(isTimed: true)
    let gate = try CommandGate()
    try register(
      "holder", Self.port,
      steps: [Self.shell("a", "\(stubbornAgent(gate, pidIn: "pid")); wait")])
    try register("next", Self.port, steps: [checkingStep(pidIn: "pid")])
    let holder = try start("holder")
    for name in ["pid", "ready"] { awaitFile(name) }
    let next = try start("next")
    let (leader, left) = (try runningGroup(), try pid(in: "pid"))
    defer { kill(left, SIGKILL) }
    runner.close()
    try groupRecord(leader, of: holder).update(to: 0)
    kill(leader, SIGTERM)
    pumpMain(until: { reapIfExited(leader) }, "前提: 起動したシェルが終わっている")

    let restarted = ManualClock()
    launchRunner(clock: restarted.makeTimers().clock)
    pumpMain(until: { restarted.readings > 0 }, "残ったプロセスが終わるのを待ち始めない")
    restarted.advance(by: JobCommand.grace.kill * 0.9)
    let readings = restarted.readings
    pumpMain(until: { restarted.readings > readings + 1 }, "前提: 時刻を進めた後も待っている")
    XCTAssertEqual(kill(left, 0), 0, "猶予より前に強制終了している")
    restarted.advance(by: JobCommand.grace.kill * 0.2)
    awaitReady()

    XCTAssertEqual(try ended(next).result("a")?.output, "alone")
    let interrupted = try stored(holder)
    XCTAssertEqual(interrupted.status, .cancelled)
    let reason = try XCTUnwrap(interrupted.steps["a"]?.reason)
    XCTAssertFalse(reason.contains("\(leader)"), "止まったので、残っているとは書かない: \(reason)")
  }

  func testProcessesLeftByAnInterruptedRecoveryAreStoppedBeforeTheNextRunStarts() throws {
    openRunner(isTimed: true)
    try register(
      "holder", Self.port, steps: [Self.shell("a", "\(stubbornSleep(pidIn: "pid")); wait")])
    try register("next", Self.port, steps: [checkingStep(pidIn: "pid")])
    _ = try start("holder")
    for name in ["pid", "pid.ready"] { awaitFile(name) }
    let next = try start("next")
    let (leader, left) = (try runningGroup(), try pid(in: "pid"))
    defer { kill(left, SIGKILL) }
    try crash()

    launchRunner(clock: ManualClock().makeTimers().clock)
    pumpMain(until: { reapIfExited(leader) }, "起動したシェルが止まらない")
    XCTAssertEqual(runner.phase, .preparing, "前提: 回収の途中")
    try crash()
    XCTAssertEqual(kill(left, 0), 0, "前提: 子が残っている")

    try reopenStoppingLeftovers()

    XCTAssertEqual(try ended(next).result("a")?.output, "alone")
  }

  func testAnInterruptedCommandThatNeverStartedIsToldApartFromOneThatDid() throws {
    openRunner()
    let gate = try CommandGate()
    try register(
      "job", steps: [Self.shell("a", "\(record("$$", in: "pid")); \(gate.wait)")])
    try register("unstarted", steps: [Self.shell("a", "touch '\(path("ran"))'")])
    let started = try start("job")
    awaitFile("pid")
    let isClosed = DispatchSemaphore(value: 0)
    runner.launchQueue.async { isClosed.wait() }
    let unstarted = try start("unstarted")
    runner.close()
    isClosed.signal()

    openRunner()

    let runs = try [started, unstarted].map { try stored($0) }
    XCTAssertEqual(runs.map(\.status), [.cancelled, .cancelled])
    let reasons = try runs.map { try XCTUnwrap($0.steps["a"]?.reason) }
    XCTAssertNotEqual(reasons[0], reasons[1])
    XCTAssertEqual(try attempts(unstarted).map(\.end?.reason), [reasons[1]])
    XCTAssertFalse(exists("ran"))
  }

  func testAProcessNotProvenToBeOursIsLeftRunningAndNoted() throws {
    for isCancelled in [false, true] {
      openRunner(isTimed: true)
      let name = "holder-\(isCancelled)"
      let gate = try CommandGate(name)
      try register(name, Self.port, steps: [anonymousStep(gate, pidIn: "pid-\(isCancelled)")])
      try register("next", Self.port, steps: [Self.shell("a", "true")])
      let holder = try start(name)
      awaitFile("pid-\(isCancelled)")
      let next = try start("next")
      let group = try runningGroup()
      defer { kill(group, SIGKILL) }
      if isCancelled { try runner.cancel(holder) }
      runner.close()
      try groupRecord(group, of: holder).update(to: 0)

      openRunner()

      XCTAssertEqual(try ended(next).status, .succeeded, name)
      XCTAssertEqual(kill(group, 0), 0, "\(name): 無関係かもしれないプロセスを止めている")
      let interrupted = try stored(holder)
      XCTAssertEqual(interrupted.status, .cancelled, name)
      let reason = try XCTUnwrap(interrupted.steps["a"]?.reason, name)
      XCTAssertTrue(reason.contains("\(group)"), reason)
      runner.close()
    }
  }

  func testRunsThatCannotContinueAreCancelledWithoutRunning() throws {
    openRunner()
    let gate = try CommandGate()
    let removed = UUID()
    folders[removed] = folders[Self.workspace]
    try register("holder", Self.port, steps: [Self.shell("a", gate.wait)])
    for (id, workspace) in [
      ("orphan", removed), ("unreadable", Self.workspace), ("kept", Self.workspace),
    ] {
      try register(
        id, Self.port, steps: [Self.shell("a", "touch '\(path(id))'")], in: workspace)
    }
    _ = try start("holder")
    let orphan = try runner.start(JobKey(workspace: removed, id: "orphan"))
    let (unreadable, kept) = (try start("unreadable"), try start("kept"))
    try execute("UPDATE runs SET definition_json = '{}' WHERE job_id = 'unreadable'")
    runner.close()
    folders[removed] = nil

    openRunner()

    XCTAssertEqual(try ended(kept).status, .succeeded)
    for (id, name) in [(orphan, "orphan"), (unreadable, "unreadable")] {
      let run = try XCTUnwrap(runner.store.run(id), name)
      XCTAssertEqual(run.status, .cancelled, name)
      XCTAssertNotNil(run.reason, name)
      XCTAssertFalse(exists(name), name)
    }
  }
}
