import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

extension JobRunnerTests {
  private func moveWorkspace(to name: String, value: String?) throws {
    try FileManager.default.createDirectory(
      atPath: path(name), withIntermediateDirectories: true)
    if let value { try write(value, to: "\(name)/value") }
    folders[Self.workspace] = path(name)
    runner.reloadEventTriggers()
  }

  func testMovingTheWorkspaceStartsNoJobAndTheNextChangeDoes() throws {
    var now = Self.at("08:00")
    openRunner { now }
    try write("1")
    for (job, on) in [("changed", "outputChanged"), ("passed", "succeeded")] {
      try register(
        job, ["triggers": [watch(["shell": "cat value", "on": on])]],
        steps: [Self.shell("a", "true")])
      check(job)
    }
    XCTAssertEqual(try settledRuns(of: "passed").count, 1, "前提: 初回の成功で起動する")

    now += 1
    try moveWorkspace(to: "b", value: "2")
    for job in ["changed", "passed"] { check(job) }
    XCTAssertEqual(try settledRuns(of: "changed").count, 0)
    XCTAssertEqual(try settledRuns(of: "passed").count, 1)

    now += 60
    try write("3", to: "b/value")
    check("changed")
    XCTAssertEqual(try settledRuns(of: "changed").count, 1)
    now += 1
    try moveWorkspace(to: "c", value: nil)
    check("passed")
    now += 60
    try write("4", to: "c/value")
    check("passed")
    XCTAssertEqual(try settledRuns(of: "passed").count, 2, "新しいフォルダで、失敗から成功に変わった")
  }

  func testMovingTheWorkspaceWhileOrbeIsClosedStartsNoJob() throws {
    var now = Self.at("08:00")
    openRunner { now }
    try write("1")
    try register(
      "job", ["triggers": [watch(["shell": "cat value"])]], steps: [Self.shell("a", "true")])
    check()
    runner.close()

    now += 60
    try FileManager.default.createDirectory(atPath: path("b"), withIntermediateDirectories: true)
    try write("2", to: "b/value")
    folders[Self.workspace] = path("b")
    openRunner { now }
    check()

    XCTAssertEqual(try settledRuns(of: "job"), [])
  }

  func testAChangeWaitingToStartIsDroppedWhenTheWorkspaceMoves() throws {
    var now = Self.at("08:00")
    openRunner { now }
    try write("1")
    let trigger = watch(["shell": "cat value", "debounceSeconds": 30])
    try register("job", ["triggers": [trigger]], steps: [Self.shell("a", "true")])
    check()
    now += 60
    try write("2")
    check()
    XCTAssertNotNil(runner.eventTriggers[Self.watched]?.state.pending, "前提: 起動を待っている")

    try moveWorkspace(to: "b", value: "1")
    now += 30
    check()

    XCTAssertEqual(try settledRuns(of: "job"), [])
  }

  func testTheResultOfACheckRunningWhenTheWorkspaceMovesIsNotUsed() throws {
    var now = Self.at("08:00")
    openRunner { now }
    try write("1")
    let gate = try CommandGate()
    try register(
      "job",
      ["triggers": [watch(["shell": "cat value; \(record("$PWD", in: "ran")); \(gate.wait)"])]],
      steps: [Self.shell("a", "true")])
    awaitFile("ran")

    try moveWorkspace(to: "b", value: "2")
    try gate.open()
    pumpMain(
      until: { runner.eventTriggers[Self.watched]?.state.lastCheck != nil }, "監視コマンドの結果が出ない")

    XCTAssertEqual(runner.eventTriggers[Self.watched]?.state.lastCheck?.folder, path("b"))
  }

  func testMovingTheWorkspaceKeepsAStoppedTriggerStopped() throws {
    var now = Self.at("08:00")
    openRunner { now }
    try write("1")
    try register(
      "job", ["triggers": [watch(["shell": "cat value"])]], steps: [Self.shell("a", "true")])
    check()
    let stopped = EventTriggerState(
      stop: .init(at: now, reason: "started too often"),
      lastCheck: runner.eventTriggers[Self.watched]?.state.lastCheck)
    try runner.store.save(JobStateChanges(triggers: [Self.watched: stopped]), now: now)
    runner.reloadEventTriggers()

    now += 60
    try moveWorkspace(to: "b", value: "2")

    XCTAssertEqual(runner.checks.count, 0)
    XCTAssertEqual(try runner.eventStates(of: Self.watched.job)["w"], stopped)
  }
}
