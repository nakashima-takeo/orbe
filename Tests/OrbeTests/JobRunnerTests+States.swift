import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

extension JobRunnerTests {
  private func listedJob(
    _ id: String, file: StaticString = #filePath, line: UInt = #line
  ) throws -> ListedJob {
    try XCTUnwrap(
      runner.listedJobs().first { $0.key.id == id }, "一覧に無い", file: file, line: line)
  }

  func testAJobIsRunningFromItsStartUntilItEnds() throws {
    try HarnessEngineTestSupport.stageBundledOrbeMcp()
    var now = Self.at("08:00")
    openRunner { now }
    let gate = try CommandGate()
    try register("child", steps: [Self.agent("a", "!permission deploy")])
    try register(
      "job",
      steps: [Self.subjob("s", "child"), Self.shell("wait", gate.wait, ["dependsOn": ["s"]])])
    XCTAssertEqual(try listedJob("job").state, .idle)

    let run = try start("job")
    let startedAt = now
    XCTAssertEqual(try listedJob("job").state, .running(since: startedAt))
    XCTAssertEqual(try listedJob("child").state, .idle, "呼ばれた実行は、呼んだ側で示す")
    XCTAssertEqual(runner.jobSummary(), .running)
    now += 60
    let hub = try conversation()
    awaitStatus(.waitingInput, run)
    pumpMain(until: { !runner.conversationWaits.isEmpty }, "確認待ちにならない")
    let wait = try XCTUnwrap(runner.conversationWaits.first)
    XCTAssertEqual(try listedJob("job").state, .waiting(wait))
    now += 60
    try allow(hub)
    pumpMain(until: { runner.conversationWaits.isEmpty }, "確認待ちが終わらない")
    XCTAssertEqual(
      try listedJob("job").state, .running(since: startedAt), "確認待ちの前後で、開始時刻は変わらない")
    try gate.open()
    XCTAssertEqual(try ended(run).status, .succeeded)

    let ended = try listedJob("job")
    XCTAssertEqual(ended.state, .idle)
    XCTAssertEqual(ended.lastEnd, now)
    XCTAssertEqual(try listedJob("child").lastEnd, now, "呼ばれた実行も、前回の実行に数える")

    now += 24 * 3600
    _ = try runner.rerun(run, from: ["wait"])
    XCTAssertEqual(try listedJob("job").state, .running(since: now), "やり直しの経過時間を、最初の開始から数えた")
  }

  func testTheLongestOfSeveralRunsAndWaitsIsShown() throws {
    try HarnessEngineTestSupport.stageBundledOrbeMcp()
    var now = Self.at("08:00")
    openRunner { now }
    let startedAt = now
    let gate = try CommandGate()
    let parallel: JobFields = ["concurrency": ["kind": "parallel", "limit": 2]]
    try register("command", parallel, steps: [Self.shell("a", gate.wait)])
    try register("agent", parallel, steps: [Self.agent("a", "!permission deploy")])
    for count in 1...2 {
      for job in ["command", "agent"] { _ = try start(job) }
      pumpMain(
        until: { runner.conversationWaits.count == count }, timeout: 20, "確認待ちが \(count) つにならない")
      now += 60
    }

    XCTAssertEqual(try listedJob("command").state, .running(since: startedAt))
    guard case .waiting(let wait) = try listedJob("agent").state else {
      return XCTFail("確認待ちを示さない")
    }
    XCTAssertEqual(wait.since, startedAt)
    try gate.open()
  }

  func testAHeldRunIsOnHoldUntilItIsReleased() throws {
    var now = Self.at("08:00")
    openRunner { now }
    let (first, second) = (try CommandGate("first"), try CommandGate("second"))
    try register(
      "job",
      steps: [
        Self.shell("a", first.wait), Self.shell("b", second.wait, ["dependsOn": ["a"]]),
        Self.shell("c", "true", ["dependsOn": ["b"]]),
      ])
    let startedAt = now
    let run = try start("job")
    let held = StepAddress(run: run, step: "b")
    try runner.hold(held)
    XCTAssertEqual(
      try listedJob("job").state, .running(since: startedAt), "前のステップが動いている間に、保留中にした")

    now += 60
    let heldAt = now
    try first.open()
    awaitStatus(.held, run)
    now += 60
    let later = StepAddress(run: run, step: "c")
    try runner.hold(later)
    XCTAssertEqual(
      try listedJob("job").state, .held(since: heldAt), "後のステップを保留しても、止まった時刻は変わらない")
    try runner.release(later)
    XCTAssertEqual(runner.jobSummary(), .running)

    var isSignalled = false
    runner.onJobsChanged = { isSignalled = true }
    try runner.release(held)
    XCTAssertTrue(isSignalled, "保留の解除で合図しない")
    XCTAssertEqual(
      try listedJob("job").state, .running(since: startedAt), "保留の前後で、開始時刻は変わらない")
    try second.open()
    XCTAssertEqual(try ended(run).status, .succeeded)
    XCTAssertEqual(try listedJob("job").state, .idle)
  }

  func testTheLongestHeldRunIsShownBeforeARunningOne() throws {
    var now = Self.at("08:00")
    openRunner { now }
    let gate = try CommandGate()
    try register(
      "job", ["concurrency": ["kind": "parallel", "limit": 3]],
      steps: [Self.shell("a", "true"), Self.shell("b", gate.wait, ["dependsOn": ["a"]])])
    let startedAt = now
    var runs = [try start("job")]
    var held: [(step: StepAddress, at: Date)] = []
    for _ in 1...2 {
      now += 60
      let step = StepAddress(run: try start("job"), step: "b")
      try runner.hold(step)
      awaitStatus(.held, step.run)
      runs.append(step.run)
      held.append((step, now))
    }

    for (step, at) in held {
      XCTAssertEqual(try listedJob("job").state, .held(since: at))
      try runner.release(step)
    }
    XCTAssertEqual(try listedJob("job").state, .running(since: startedAt))
    try gate.open()
    for run in runs { XCTAssertEqual(try ended(run).status, .succeeded) }
  }

  func testOnlyStartedRunsOfItsOwnPutAJobOnHold() throws {
    var now = Self.at("08:30")
    openRunner { now }
    let (child, database) = (try CommandGate("child"), try CommandGate("database"))
    let steps = [Self.shell("a", child.wait), Self.shell("b", "true", ["dependsOn": ["a"]])]
    let usesDatabase: JobFields = ["resources": ["db"]]
    try register("child", steps: steps)
    try register("caller", steps: [Self.subjob("s", "child")])
    try register("holder", usesDatabase, steps: [Self.shell("a", database.wait)])
    try register("queued", usesDatabase, steps: [Self.shell("a", "true")])
    try register("planned", ["triggers": [Self.hourly()]], steps: [Self.shell("a", "true")])
    let startedAt = now
    let caller = try start("caller")
    pumpMain(until: { runner.runs[caller]?.steps["s"]?.calledRun != nil }, "前提: ジョブを呼ぶ")
    let called = try XCTUnwrap(runner.runs[caller]?.steps["s"]?.calledRun)
    let holder = try start("holder")
    let queued = try start("queued")
    try runner.hold(StepAddress(run: called, step: "b"))
    try runner.hold(StepAddress(run: queued, step: "a"))
    try runner.hold(planned("planned", "09:00"))

    now = Self.at("09:30")
    runner.tick()
    try child.open()
    awaitStatus(.held, called)

    XCTAssertEqual(try listedJob("child").state, .idle, "呼ばれた実行は、呼んだ側で示す")
    XCTAssertEqual(try listedJob("caller").state, .running(since: startedAt))
    XCTAssertEqual(try stored(queued).status, .queued, "前提: 始まっていない")
    XCTAssertEqual(try listedJob("queued").state, .idle)
    XCTAssertEqual(try listedJob("planned").state, .idle)
    try runner.release(StepAddress(run: called, step: "b"))
    try database.open()
    for run in [caller, holder] { XCTAssertEqual(try ended(run).status, .succeeded) }
  }

  func testAFailureAndAProblemAreShownUntilTheyAreSolved() throws {
    let now = Self.at("08:00")
    openRunner { now }
    try register(
      "job", ["triggers": [Self.event(["when": "trigger.payload > 1"])]],
      steps: [Self.shell("a", "exit 1")])
    XCTAssertEqual(try ended(start("job")).status, .failed)
    XCTAssertEqual(try listedJob("job").state, .failed(at: now))
    XCTAssertEqual(runner.jobSummary(), .failed)

    _ = try emit(.string("x"))
    guard case .problem(.condition, since: now) = try listedJob("job").state else {
      return XCTFail("条件の誤りを示さない")
    }

    try runner.setEnabled(false, JobStoreTests.key("job"))
    XCTAssertEqual(try listedJob("job").state, .disabled)
    XCTAssertEqual(runner.jobSummary(), .disabled)
  }

  func testAnIdleJobShowsItsNextStart() throws {
    let now = Self.at("08:30")
    openRunner { now }
    let steps = [Self.shell("a", "true")]
    try register("hourly", ["triggers": [Self.hourly()]], steps: steps)
    try register(
      "two",
      ["triggers": [Self.hourly("late", from: "23:30"), Self.hourly("soon", from: "08:45")]],
      steps: steps)
    try register("manual", steps: steps)
    let leapDay: JobFields = [
      "id": "t", "kind": "schedule", "rule": ["kind": "cron", "expression": "0 9 29 2 *"],
    ]
    try register("leap", ["triggers": [leapDay]], steps: steps)
    try runner.skip(planned("hourly", "09:00"))

    let jobs = runner.listedJobs()

    XCTAssertEqual(jobs.map(\.key.id), ["two", "hourly", "leap", "manual"])
    XCTAssertEqual(
      jobs.map(\.nextStart), [Self.at("08:45"), Self.at("10:00"), nil, nil],
      "次の 2/29 は 1 年より先で今年の日付に見えるので、出さない")
  }

  func testJobsWithoutTheirWorkspaceAreLeftOut() throws {
    let other = UUID()
    folders[other] = path("")
    openRunner()
    try register("failing", steps: [Self.shell("a", "exit 1")], in: other)
    try register("job", steps: [Self.shell("a", "true")])
    _ = try ended(runner.start(JobKey(workspace: other, id: "failing")))
    XCTAssertEqual(runner.jobSummary(), .failed)

    folders[other] = nil

    XCTAssertEqual(runner.listedJobs().map(\.key.id), ["job"])
    XCTAssertEqual(runner.jobSummary(), .idle)
  }

  func testRunsTakenOverAreRunningFromTheRestart() throws {
    var now = Self.at("08:00")
    openRunner { now }
    let gate = try CommandGate()
    let usesDatabase: JobFields = ["resources": ["db"], "dependsOn": ["a"]]
    let steps = [Self.shell("a", "true"), Self.shell("b", gate.wait, usesDatabase)]
    let waiting = ["first", "second", "third"]
    for id in ["holder"] + waiting { try register(id, steps: steps) }
    try register("queued", ["resources": ["db"]], steps: [Self.shell("a", "true")])
    let holder = try start("holder")
    pumpMain(until: { runner.runs[holder]?.steps["b"]?.status == .running }, "前提: db を先に使う")
    let runs = try waiting.map { try start($0) }
    pumpMain(
      until: { runs.allSatisfy { runner.runs[$0]?.steps["a"]?.status == .succeeded } },
      "前のステップが終わらない")
    let queued = try start("queued")
    XCTAssertEqual(try listedJob("queued").state, .idle, "順番待ちの実行だけで、動作中にした")

    for restart in 1...2 {
      now += 3600
      try crash()
      launchRunner { now }
      var isHidden = false
      runner.store.whenSettled { [runner] in
        isHidden = runner.listedJobs().isEmpty && runner.jobSummary() == nil
      }
      awaitReady()

      XCTAssertTrue(isHidden, "動いていた実行を引き継ぐ前に、状態を示した")
      for id in waiting.dropFirst(restart - 1) {
        XCTAssertEqual(try listedJob(id).state, .running(since: now), "\(restart) 回目: \(id)")
      }
      XCTAssertEqual(try listedJob("queued").state, .idle)
    }
    try gate.open()
    for run in runs.dropFirst() + [queued] { XCTAssertEqual(try ended(run).status, .succeeded) }
  }

  func testAHeldRunTakenOverIsOnHoldFromTheRestart() throws {
    var now = Self.at("08:00")
    openRunner { now }
    let gate = try CommandGate()
    try register(
      "job", steps: [Self.shell("a", "true"), Self.shell("b", gate.wait, ["dependsOn": ["a"]])])
    let run = try start("job")
    let held = StepAddress(run: run, step: "b")
    try runner.hold(held)
    awaitStatus(.held, run)

    for restart in 1...2 {
      now += 3600
      try crash()
      openRunner { now }
      XCTAssertEqual(try listedJob("job").state, .held(since: now), "再起動 \(restart) 回目")
    }
    let restartedAt = now

    now += 60
    try runner.release(held)
    XCTAssertEqual(try listedJob("job").state, .running(since: restartedAt))
    try gate.open()
    XCTAssertEqual(try ended(run).status, .succeeded)
  }

  func testEveryChangeOfTheStatesIsSignalled() throws {
    openRunner()
    var count = 0
    runner.onJobsChanged = { count += 1 }
    func signalled(_ change: () throws -> Void) rethrows -> Bool {
      let before = count
      try change()
      return count > before
    }

    let error = Self.event(["when": "trigger.payload > 1"])
    XCTAssertTrue(
      try signalled {
        try register("job", ["triggers": [error]], steps: [Self.shell("a", "exit 1")])
      })
    var run: UUID?
    XCTAssertTrue(try signalled { run = try start("job") })
    var states: [JobState] = []
    runner.onJobsChanged = { [unowned self] in states += runner.listedJobs().map(\.state) }
    _ = try ended(XCTUnwrap(run))
    guard case .failed = states.last else { return XCTFail("合図のときに、終了を読めない") }
    runner.onJobsChanged = { count += 1 }
    XCTAssertTrue(try signalled { _ = try emit(.string("x")) }, "条件の誤りで合図しない")
    XCTAssertTrue(try signalled { try runner.setEnabled(false, JobStoreTests.key("job")) })
    XCTAssertTrue(try signalled { _ = try runner.delete(JobStoreTests.key("job")) })
    XCTAssertTrue(signalled { runner.abandon("broken") }, "ジョブの DB が使えなくなっても合図しない")
  }
}
