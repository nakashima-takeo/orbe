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

  /// `now` を決めた後に、その時刻の確認が終わるまで待つ。
  func check(_ job: String = "job", file: StaticString = #filePath, line: UInt = #line) {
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
    let payload = "{{trigger.payload.output}}|{{trigger.payload.json}}|{{trigger.payload.exitCode}}"
    try register(
      "job", ["triggers": [watch()]],
      steps: [Self.shell("a", "echo \"$V\"", ["env": ["V": payload]])])
    check()
    now += 60
    check()
    XCTAssertEqual(try runs(of: "job"), [], "変わっていないのに起動した")

    now += 60
    try write("2")
    check()
    XCTAssertEqual(try settledRuns(of: "job").map { $0.result("a")?.output }, ["2|2|0"])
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
    XCTAssertEqual(
      try settledRuns(of: "job").map { $0.result("a")?.output }, ["2|2|0", "3|3|0"])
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

  /// 監視コマンドの出力はどこにも残らないので、理由に無いと、打ち間違いの原因を追えない。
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

  /// 続いた失敗は 1 回だけ知らせる。標準エラーの時刻などが毎回変わっても、別の問題とみなさない。標準エラーは、認証の情報を含むことが
  /// あるので、知らせに出さない。
  func testALastingFailureIsReportedOnceEvenIfItsErrorOutputChanges() throws {
    var now = Self.at("08:00")
    openRunner { now }
    try register(
      "job", ["triggers": [watch(["shell": "uuidgen >&2; exit 1"])]],
      steps: [Self.shell("a", "true")])
    for _ in 0..<4 {
      check()
      now += 60
    }
    XCTAssertEqual(runner.eventTriggers[Self.watched]?.reported, [.check: "exited with 1"])
  }

  /// エラーメッセージには、確認ごとのフォルダの名前が入る。そのまま理由にすると、確認のたびに、別の問題として知らせる。
  func testAFolderThatCannotBeCreatedIsReportedOnce() throws {
    var now = Self.at("08:00")
    openRunner { now }
    try blockRunFolders()
    try register("job", ["triggers": [watch()]], steps: [Self.shell("a", "true")])
    var reasons: Set<String?> = []
    for _ in 0..<2 {
      check()
      reasons.insert(runner.eventTriggers[Self.watched]?.reported[.check])
      now += 60
    }
    XCTAssertEqual(reasons, ["could not create the artifacts folder: Not a directory"])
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

  /// SIGTERM を無視する監視コマンドを動かしたまま、Orbe が強制終了した状態にして、その確認を返す。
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

  /// 片付け終えた監視コマンドの番号は、無関係なプロセスが使っていることがある。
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
