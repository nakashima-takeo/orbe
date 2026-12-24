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

  private func write(_ value: String) throws {
    try value.write(toFile: path("value"), atomically: true, encoding: .utf8)
  }

  /// `now` を決めた後に、その時刻の確認が終わるまで待つ。
  private func check(file: StaticString = #filePath, line: UInt = #line) {
    let time = runner.now()
    runner.tick()
    pumpMain(
      until: { runner.eventTriggers[Self.watched]?.state.lastCheck?.at == time },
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

  // MARK: - ジョブの実行の間の変化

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

  func testRemovingTheTriggerStopsTheCommand() throws {
    openRunner()
    let gate = try CommandGate()
    try register(
      "job", ["triggers": [watch(["shell": "\(record("$$", in: "pid")); \(gate.wait)"])]],
      steps: [Self.shell("a", "true")])
    awaitFile("pid")
    try register("job", steps: [Self.shell("a", "true")])
    assertGone(try pid(in: "pid"))
  }
}
