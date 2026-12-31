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
