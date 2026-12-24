import Foundation
import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ジョブの実行の間に監視コマンドが見つける変化。ジョブ自身によるものかを見分けられない。
///
/// 壊れると何が起きるか: ジョブが、自分の変更でもう一度起動する。ほかの人の変更を、自分によるものとみなして見落とす。
extension JobRunnerTests {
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
}
