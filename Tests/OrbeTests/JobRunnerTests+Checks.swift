import Darwin
import Foundation
import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

extension JobRunnerTests {
  static let watched = TriggerAddress(job: JobStoreTests.key("job"), trigger: "w")

  func watch(_ fields: JobFields = [:]) -> JobFields {
    let trigger: JobFields = [
      "id": "w", "kind": "watchCommand", "shell": "cat '\(path("value"))'", "intervalSeconds": 60,
      "on": "outputChanged",
    ]
    return trigger.merging(fields) { $1 }
  }

  func write(_ value: String, to name: String = "value") throws {
    try value.write(toFile: path(name), atomically: true, encoding: .utf8)
  }

  func check(
    _ job: String = "job", trigger: String = "w", file: StaticString = #filePath,
    line: UInt = #line
  ) {
    let time = runner.now()
    let trigger = TriggerAddress(job: JobStoreTests.key(job), trigger: trigger)
    runner.tick()
    pumpMain(
      until: { runner.eventTriggers[trigger]?.state.lastCheck?.at == time },
      "監視コマンドの結果が出ない", file: file, line: line)
  }

  func testAChangeOfTheOutputStartsTheJob() throws {
    var now = Self.at("08:00")
    openRunner { now }
    try write("1")
    try register(
      "job", ["triggers": [watch()]],
      steps: [Self.shell("a", "echo \"$V\"", ["env": ["V": "{{trigger.payload}}"]])])
    check()
    now += 60
    check()
    XCTAssertEqual(try runs(of: "job"), [], "変わっていないのに起動した")

    now += 60
    try write("2")
    check()
    let payloads = try [2, 3].map {
      try JSONValue(json: Data(#"{"json":\#($0),"output":"\#($0)"}"#.utf8))
    }
    XCTAssertEqual(
      try settledRuns(of: "job").map { $0.result("a")?.json }, [payloads[0]])
    now += 60
    check()
    let folders = try jobsFolder().appendingPathComponent("runs").path
    pumpMain(
      until: { (try? FileManager.default.contentsOfDirectory(atPath: folders).count) == 1 },
      "監視コマンドを動かすたびに、フォルダが残る")
    runner.close()

    now += 60
    try write("3")
    openRunner { now }
    check()
    XCTAssertEqual(try settledRuns(of: "job").map { $0.result("a")?.json }, payloads)
  }

  func testAChangeThatDoesNotMatchTheConditionBecomesTheOneToCompareWith() throws {
    var now = Self.at("08:00")
    openRunner { now }
    try write("1")
    try register(
      "job", ["triggers": [watch(["when": "trigger.payload.output != '2'"])]],
      steps: [Self.shell("a", "true")])
    check()
    for (value, starts) in [("2", 0), ("1", 1)] {
      now += 60
      try write(value)
      check()
      XCTAssertEqual(try settledRuns(of: "job").count, starts, value)
    }
  }

  func testACommandStartsTheJobWhenItBeginsToSucceed() throws {
    var now = Self.at("08:00")
    openRunner { now }
    try register(
      "job", ["triggers": [watch(["on": "succeeded"])]], steps: [Self.shell("a", "true")])
    check()
    XCTAssertEqual(try runner.eventStates(of: Self.watched.job)["w"]?.lastCheck?.exitCode, 1)
    try write("1")
    for _ in 0..<2 {
      now += 60
      check()
    }
    XCTAssertEqual(try settledRuns(of: "job").count, 1)
  }

  func testTheCommandRunsAtEachIntervalWithoutAnyOtherEvent() throws {
    var shift: TimeInterval = 0
    openRunner { Date() + shift }
    try write("1")
    try register("job", ["triggers": [watch()]], steps: [Self.shell("a", "true")])
    let lastCheck = { self.runner.eventTriggers[Self.watched]?.state.lastCheck?.at }
    pumpMain(until: { lastCheck() != nil }, "登録した直後に動かない")
    for change in [-3600.0, 59] {
      shift += change
      NotificationCenter.default.post(name: .NSSystemClockDidChange, object: nil)
      nextTurn()
    }
    let previous = try XCTUnwrap(lastCheck())

    pumpMain(until: { lastCheck() != previous }, "間隔が過ぎても動かない")
  }

  func testAChangeFoundWhileTheClockGoesBackStartsTheJobAtOnce() throws {
    var now = Self.at("08:00")
    openRunner { now }
    try write("1")
    try register("job", ["triggers": [watch()]], steps: [Self.shell("a", "true")])
    check()
    now += 60
    try write("2")
    runner.tick()
    now -= 3600
    pumpMain(until: { runner.checks.isEmpty }, "監視コマンドが終わらない")

    XCTAssertEqual(try settledRuns(of: "job").count, 1)
  }

  func testTheCommandRunsOnlyInTheHoursAndItsLastChangeIsKept() throws {
    var now = Self.at("17:00")
    openRunner { now }
    try write("1")
    let hours = ["from": "09:00", "to": "18:00"]
    try register(
      "job", ["triggers": [watch(["activeHours": hours])]],
      steps: [Self.shell("a", "echo \"$V\"", ["env": ["V": "{{trigger.payload.output}}"]])])
    check()
    try write("2")
    now = Self.at("17:59")
    runner.tick()
    XCTAssertFalse(runner.checks.isEmpty, "時間帯の間は、`tick` の中で動かし始める")
    now = Self.at("18:01")
    pumpMain(until: { runner.checks.isEmpty }, "監視コマンドが終わらない")

    now = Self.at("20:00")
    runner.tick()
    XCTAssertTrue(runner.checks.isEmpty)
    XCTAssertEqual(try runs(of: "job"), [])

    now = Self.at("33:00")
    runner.tick()
    XCTAssertEqual(try settledRuns(of: "job").map { $0.result("a")?.output }, ["2"])
  }

  func testAHungCommandIsStoppedAndRunsAgain() throws {
    var now = Self.at("08:00")
    openRunner(isTimed: true) { now }
    let gate = try CommandGate()
    try register(
      "job", ["triggers": [watch(["shell": "\(record("$$", in: "pid")); \(gate.wait)"])]],
      steps: [Self.shell("a", "true")])
    awaitFile("pid")

    try pass(10 * 60, "10 分後の打ち切り")

    assertGone(try pid(in: "pid"))
    pumpMain(until: { runner.checks.isEmpty }, "監視コマンドが終わらない")
    now += 60
    runner.tick()
    XCTAssertFalse(runner.checks.isEmpty)
  }

  func testAnOutputTooLongToCompareIsAFailure() throws {
    var now = Self.at("08:00")
    openRunner { now }
    try write("1" + String(repeating: "x", count: StepOutput.limit))
    try register("job", ["triggers": [watch()]], steps: [Self.shell("a", "true")])
    check()
    now += 60
    try write("2" + String(repeating: "x", count: StepOutput.limit))
    check()
    let last = try runner.eventStates(of: Self.watched.job)["w"]?.lastCheck
    XCTAssertEqual(last?.succeeded, false)
    XCTAssertNotNil(last?.reason)
  }

  func testTheReasonOfAFailedCheckShowsTheEndOfItsErrorOutput() throws {
    let long = String(repeating: "x", count: 1000)
    let cases = [
      (
        #"printf 'no such\ttool\n\n\033check the path.\n \n' >&2; exit 127"#,
        "127; stderr: no such tool check the path."
      ),
      ("printf 'cut\\n\(long)' >&2; exit 2", "2; stderr: \(long)"),
      ("echo ' ' >&2; exit 3", "3"),
    ]
    openRunner()
    for (index, (command, reason)) in cases.enumerated() {
      let job = "job\(index)"
      try register(
        job, ["triggers": [watch(["shell": command])]], steps: [Self.shell("a", "true")])
      let trigger = TriggerAddress(job: JobStoreTests.key(job), trigger: "w")
      pumpMain(
        until: { runner.eventTriggers[trigger]?.state.lastCheck != nil }, "監視コマンドの結果が出ない")
      XCTAssertEqual(
        runner.eventTriggers[trigger]?.state.lastCheck?.reason, "exited with \(reason)")
    }
  }

  func testACheckWhoseFolderCannotBeCreatedSaysWhy() throws {
    let now = Self.at("08:00")
    openRunner { now }
    try blockRunFolders()
    try register("job", ["triggers": [watch()]], steps: [Self.shell("a", "true")])
    check()
    XCTAssertEqual(
      runner.eventTriggers[Self.watched]?.state.lastCheck?.reason,
      "could not create the artifacts folder: Not a directory")
  }

  func testAResultThatCannotBeSavedIsCheckedAgain() throws {
    var now = Self.at("08:00")
    openRunner { now }
    try write("1")
    try register("job", ["triggers": [watch()]], steps: [Self.shell("a", "true")])
    check()
    try execute(
      "CREATE TRIGGER full BEFORE UPDATE OF check_json ON triggers"
        + " WHEN NEW.check_json IS NOT OLD.check_json BEGIN SELECT RAISE(ABORT, 'full'); END")
    now += 60
    try write("2")
    runner.tick()
    pumpMain(
      until: { runner.eventTriggers[Self.watched]?.checkRetryAt != nil }, "前提: 保存に失敗している")
    XCTAssertEqual(try runs(of: "job"), [])

    try execute("DROP TRIGGER full")
    now += JobRunner.saveRetryInterval
    check()
    XCTAssertEqual(try settledRuns(of: "job").count, 1)
  }

  func testAWatchCommandWhoseProcessCannotBeRecordedNeverRuns() throws {
    var now = Self.at("08:00")
    openRunner { now }
    try register("job", steps: [Self.shell("a", "true")])
    try execute(
      "CREATE TRIGGER full BEFORE INSERT ON open_checks BEGIN SELECT RAISE(ABORT, 'full'); END")
    try register(
      "job", ["triggers": [watch(["shell": "touch '\(path("ran"))'"])]],
      steps: [Self.shell("a", "true")])
    pumpMain(until: { runner.checks.isEmpty }, "監視コマンドが終わらない")
    XCTAssertFalse(exists("ran"))

    try execute("DROP TRIGGER full")
    now += JobRunner.saveRetryInterval
    check()
    XCTAssertTrue(exists("ran"))
  }

  func testQuittingWaitsUntilTheCommandIsGone() throws {
    openRunner()
    let gate = try CommandGate()
    try register(
      "job", ["triggers": [watch(["shell": "\(record("$$", in: "pid")); \(gate.wait)"])]],
      steps: [Self.shell("a", "true")])
    awaitFile("pid")
    let command = try pid(in: "pid")

    let stopping = runner.beginShutdown()

    var isRunningAfterStop: Bool?
    Task {
      await stopping?.value
      isRunningAfterStop = kill(command, 0) == 0
    }
    pumpMain(until: { isRunningAfterStop != nil }, "止まったことが届かない")
    XCTAssertEqual(isRunningAfterStop, false)
    XCTAssertEqual(try runner.store.openChecks(), [])
  }

  private func leaveCommand(holding gate: CommandGate) throws -> OpenWatchCheck {
    openRunner(isTimed: true)
    let script =
      "test -e '\(path("pid"))' && exit; trap '' TERM; \(record("$$", in: "pid")); \(gate.wait)"
    try register(
      "job", ["triggers": [watch(["shell": script])]], steps: [Self.shell("a", "true")])
    awaitFile("pid")
    let check = try XCTUnwrap(runner.store.openChecks().first)
    try crash()
    XCTAssertEqual(kill(check.processGroup, 0), 0, "前提: プロセスが残っている")
    return check
  }

  func testALeftoverCommandIsStoppedAtTheNextStart() throws {
    let gate = try CommandGate()
    let command = try leaveCommand(holding: gate).processGroup
    defer { kill(command, SIGKILL) }

    try reopenStoppingLeftovers()

    assertGone(command)
  }

  func testAProcessUsingTheNumberOfAFinishedCommandIsLeftRunning() throws {
    let gate = try CommandGate()
    let check = try leaveCommand(holding: gate)
    defer { kill(check.processGroup, SIGKILL) }
    let record = try groupRecord(check.processGroup, of: check.id)
    XCTAssertTrue(record.exists, "前提: 片付け終えるまでは記録がある")
    record.remove()

    openRunner()

    XCTAssertFalse(try runner.store.openChecks().contains(check))
    XCTAssertEqual(kill(check.processGroup, 0), 0, "無関係かもしれないプロセスを止めている")
  }

  func testTheCommandStopsWhenItsTriggerIsNoLongerUsed() throws {
    openRunner()
    let gate = try CommandGate()
    let steps = [Self.shell("a", "true")]
    let changes: [(String, (JobKey) throws -> Void)] = [
      (
        "changed",
        { [self] in try register($0.id, ["triggers": [watch()]], steps: steps, in: $0.workspace) }
      ),
      ("disabled", { [self] in try runner.setEnabled(false, $0) }),
      ("deleted", { [self] in XCTAssertTrue(try runner.delete($0)) }),
      (
        "removed",
        { [self] in
          folders[$0.workspace] = nil
          runner.removeWorkspace($0.workspace)
        }
      ),
    ]
    for (name, change) in changes {
      let job = JobKey(workspace: UUID(), id: "job")
      folders[job.workspace] = path("")
      let script = "\(record("$$", in: name)); \(gate.wait)"
      try register(
        job.id, ["triggers": [watch(["shell": script])]], steps: steps, in: job.workspace)
      awaitFile(name)

      try change(job)

      assertGone(try pid(in: name))
    }
  }
}
