import Darwin
import Foundation
import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 監視コマンドによる起動。監視コマンドは、ファイル `value` の中身を見る。
///
/// 壊れると何が起きるか: 監視している対象が変わってもジョブが動かないか、変わっていないのに動く。ジョブ自身の変更で起動が際限なく続く。Orbe を
/// 終了した後も、監視コマンドのプロセスが残る。
extension JobRunnerTests {
  private static let watched = TriggerAddress(job: JobStoreTests.key("job"), trigger: "w")

  private func watch(_ fields: JobFields = [:]) -> JobFields {
    let trigger: JobFields = [
      "id": "w", "kind": "watchCommand", "shell": "cat '\(path("value"))'", "intervalSeconds": 60,
      "on": "outputChanged",
    ]
    return trigger.merging(fields) { $1 }
  }

  private func write(_ value: String, to name: String = "value") throws {
    try value.write(toFile: path(name), atomically: true, encoding: .utf8)
  }

  /// `now` を決めた後に、その時刻の確認が終わるまで待つ。
  private func check(_ job: String = "job", file: StaticString = #filePath, line: UInt = #line) {
    let time = runner.now()
    let trigger = TriggerAddress(job: JobStoreTests.key(job), trigger: "w")
    runner.tick()
    pumpMain(
      until: { runner.eventTriggers[trigger]?.state.lastCheck?.at == time },
      "監視コマンドの結果が出ない", file: file, line: line)
  }

  // MARK: - 変化による起動

  /// 初回は、比べるものが無いので起動しない。Orbe を起動し直しても、前回の結果と比べる。
  func testAChangeOfTheOutputStartsTheJob() throws {
    var now = Self.at("08:00")
    openRunner { now }
    try write("1")
    try register(
      "job", ["triggers": [watch()]],
      steps: [Self.shell("a", "echo \"$V\"", ["env": ["V": "{{trigger.payload.output}}"]])])
    check()
    now += 60
    check()
    XCTAssertEqual(try runs(of: "job"), [], "変わっていないのに起動した")

    now += 60
    try write("2")
    check()
    XCTAssertEqual(try settledRuns(of: "job").map { $0.result("a")?.output }, ["2"])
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
    XCTAssertEqual(try settledRuns(of: "job").map { $0.result("a")?.output }, ["2", "3"])
  }

  func testACommandStartsTheJobWhenItBeginsToSucceed() throws {
    var now = Self.at("08:00")
    openRunner { now }
    try register(
      "job", ["triggers": [watch(["on": "succeeded"])]], steps: [Self.shell("a", "true")])
    check()
    XCTAssertEqual(
      try runner.eventStates(of: Self.watched.job)["w"]?.lastCheck?.reason, "exited with 1")
    try write("1")
    for _ in 0..<2 {
      now += 60
      check()
    }
    XCTAssertEqual(try settledRuns(of: "job").count, 1)
  }

  /// 時計が戻っても、戻った分だけ長く待つことは無い。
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

  /// 時間帯の間に動かし始めれば、終わったのが時間帯の外でも、見つけた変化を捨てない。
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

  /// 応答しなくなったコマンドのために、監視が止まったままにならない。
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

  /// 途中までの出力を比べると、残らなかった部分の変化を見落とす。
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

  // MARK: - ジョブの実行の間の変化

  /// 始まるのを待つ実行がある間の変化は、その実行が扱う。1 つの実行が長いジョブで、待つ実行を増やし続けない。
  func testTheCommandDoesNotRunWhileARunWaitsToStart() throws {
    var now = Self.at("08:00")
    openRunner { now }
    let gate = try CommandGate()
    try write("1")
    try register(
      "job", ["triggers": [watch()], "concurrency": ["kind": "queue"]],
      steps: [Self.shell("a", gate.wait)])
    check()
    for value in ["2", "3"] {
      now += 60
      try write(value)
      runner.tick()
      XCTAssertFalse(runner.checks.isEmpty, "動かすときは、`tick` の中で動かし始める")
      check()
    }
    XCTAssertEqual(try runs(of: "job").map(\.status), [.running, .queued])

    now += 60
    try write("4")
    runner.tick()
    XCTAssertTrue(runner.checks.isEmpty)

    try gate.open()
    pumpMain(until: { (try? self.runs(of: "job").count) == 3 }, "待っていた実行が始まっても、変化を見つけない")
  }

  /// 見送ったことは、実行 1 つにつき 1 回だけ履歴に残す。
  func testTheJobsOwnChangeDoesNotStartItAgain() throws {
    var now = Self.at("08:00")
    openRunner { now }
    try write("1")
    try register(
      "job", ["triggers": [watch()]], steps: [Self.shell("a", "echo more >> '\(path("value"))'")])
    check()
    now += 60
    try write("2")
    check()
    _ = try settledRuns(of: "job")

    now += 10
    check()
    XCTAssertEqual(try runs(of: "job").map(\.status), [.succeeded, .skipped])
    now += 60
    check()
    XCTAssertEqual(try runs(of: "job").count, 2)
  }

  /// `skip` のジョブで、終わった直後の確認が翌朝になると、夜の間のほかの変化も、ジョブ自身によるものとして見送る。ほかの指定で夜に
  /// 確認すると、実行の間の変化が、時間帯の外のものとして捨てられ、翌朝に起動しない。
  func testAChangeAroundARunThatEndsAfterTheHoursStartsTheJobTheNextMorning() throws {
    var now = Self.at("17:00")
    openRunner { now }
    let gate = try CommandGate()
    let jobs = ["skip", "queue"]
    for job in jobs {
      try write("1", to: job)
      let trigger = watch([
        "shell": "cat '\(path(job))'", "activeHours": ["from": "09:00", "to": "18:00"],
      ])
      try register(
        job, ["triggers": [trigger], "concurrency": ["kind": job]],
        steps: [Self.shell("a", gate.wait)])
      check(job)
    }
    for job in jobs { try write("2", to: job) }
    now = Self.at("17:59")
    for job in jobs {
      check(job)
      XCTAssertEqual(try runs(of: job).map(\.status), [.running], job)
    }

    try write("3", to: "queue")
    now = Self.at("18:01")
    try gate.open()
    for job in jobs { _ = try settledRuns(of: job) }
    check("skip")
    now = Self.at("23:00")
    try write("3", to: "skip")

    now = Self.at("33:00")
    for job in jobs {
      check(job)
      XCTAssertEqual(try settledRuns(of: job).map(\.status), [.succeeded, .succeeded], job)
    }
  }

  func testAQueuedJobThatKeepsChangingWhatItWatchesIsStopped() throws {
    var now = Self.at("08:00")
    openRunner { now }
    try write("1")
    try register(
      "job", ["triggers": [watch()], "concurrency": ["kind": "queue"]],
      steps: [Self.shell("a", "echo more >> '\(path("value"))'")])
    check()
    try write("2")
    for _ in 0..<20 where runner.eventTriggers[Self.watched]?.state.stop == nil {
      now += 10 * 60
      check()
      _ = try settledRuns(of: "job")
    }
    XCTAssertEqual(
      try runner.eventStates(of: Self.watched.job)["w"]?.stop?.reason,
      "started 10 times in a row because of changes made during its own runs")
    XCTAssertEqual(try runs(of: "job").count, 11, "最初の 1 回は、利用者の変更による起動")
  }

  // MARK: - 保存とプロセス

  /// 結果を保存できなければ、起動もしない。保存できるようになってから、同じ変化で 1 回だけ起動する。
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

  /// プロセスの記録が無いコマンドが動くと、Orbe が強制終了した後に、残ったプロセスを見つけられない。
  func testAWatchCommandWhoseProcessCannotBeRecordedNeverRuns() throws {
    var now = Self.at("08:00")
    openRunner { now }
    try register("job", steps: [Self.shell("a", "true")])
    try execute(
      "CREATE TRIGGER full BEFORE UPDATE OF check_group ON triggers"
        + " WHEN NEW.check_group IS NOT NULL BEGIN SELECT RAISE(ABORT, 'full'); END")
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

  func testALeftoverCommandIsStoppedAtTheNextStart() throws {
    openRunner(isTimed: true)
    let gate = try CommandGate()
    let script =
      "test -e '\(path("pid"))' && exit; trap '' TERM; \(record("$$", in: "pid")); \(gate.wait)"
    try register(
      "job", ["triggers": [watch(["shell": script])]], steps: [Self.shell("a", "true")])
    awaitFile("pid")
    let command = try pid(in: "pid")
    defer { kill(command, SIGKILL) }
    runner.close()
    XCTAssertEqual(kill(command, 0), 0, "前提: プロセスが残っている")

    openRunner()

    assertGone(command)
  }

  /// 使わなくなったきっかけのコマンドが動き続けても、画面に出ないので気づけない。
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
