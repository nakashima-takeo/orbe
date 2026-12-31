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
    try register("child", steps: [Self.agent("a", "!permission deploy")])
    try register("job", steps: [Self.subjob("s", "child")])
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
    if runner.runs[run] != nil {
      XCTAssertEqual(
        try listedJob("job").state, .running(since: startedAt), "確認待ちの前後で、始まりは変わらない")
    }
    XCTAssertEqual(try ended(run).status, .succeeded)

    let ended = try listedJob("job")
    XCTAssertEqual(ended.state, .idle)
    XCTAssertEqual(ended.lastEnd, now)
    XCTAssertEqual(try listedJob("child").lastEnd, now, "呼ばれた実行も、前回に数える")
    XCTAssertEqual(runner.runningSince, [:])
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
    try runner.skip(planned("hourly", "09:00"))

    let jobs = runner.listedJobs()

    XCTAssertEqual(jobs.map(\.key.id), ["two", "hourly", "manual"])
    XCTAssertEqual(jobs.map(\.nextStart), [Self.at("08:45"), Self.at("10:00"), nil])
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
    for id in ["holder", "job"] { try register(id, steps: steps) }
    let holder = try start("holder")
    pumpMain(until: { runner.runs[holder]?.steps["b"]?.status == .running }, "前提: 先に使う")
    let run = try start("job")
    pumpMain(until: { runner.runs[run]?.steps["a"]?.status == .succeeded }, "前のステップが終わらない")
    now += 3600
    try crash()

    launchRunner { now }
    XCTAssertEqual(runner.listedJobs(), [], "続きを読み終えるまで、状態を示さない")
    XCTAssertNil(runner.jobSummary())
    awaitReady()

    XCTAssertEqual(try listedJob("job").state, .running(since: now))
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

    XCTAssertTrue(try signalled { try register("job", steps: [Self.shell("a", "exit 1")]) })
    var run: UUID?
    XCTAssertTrue(try signalled { run = try start("job") })
    var states: [JobState] = []
    runner.onJobsChanged = { [unowned self] in states += runner.listedJobs().map(\.state) }
    _ = try ended(XCTUnwrap(run))
    guard case .failed = states.last else { return XCTFail("合図のときに、終わりを読めない") }
    runner.onJobsChanged = { count += 1 }
    XCTAssertTrue(try signalled { try runner.setEnabled(false, JobStoreTests.key("job")) })
    XCTAssertTrue(try signalled { _ = try runner.delete(JobStoreTests.key("job")) })
  }
}
