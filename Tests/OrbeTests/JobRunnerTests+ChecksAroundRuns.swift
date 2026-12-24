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

  /// 前回の結果と比べ続ける書き換えでは、次に見つける変化がジョブ自身によるものかもしれないことも残る。
  /// 終わった直後の確認が動いている間に書き換えても同じ。
  func testTheJobsOwnChangeDoesNotStartItAgainAfterTheIntervalIsChanged() throws {
    var now = Self.at("08:00")
    openRunner { now }
    for job in ["before", "during"] {
      let steps = [Self.shell("a", "echo more >> '\(path(job))'")]
      let setInterval = { [self] (interval: Int) in
        let trigger = watch(["shell": "cat '\(path(job))'", "intervalSeconds": interval])
        try register(job, ["triggers": [trigger]], steps: steps)
      }
      try write("1", to: job)
      try setInterval(60)
      check(job)
      now += 60
      try write("2", to: job)
      check(job)
      _ = try settledRuns(of: job)

      if job == "during" {
        now += 10
        runner.tick()
        XCTAssertTrue(runner.checks.keys.contains { $0.job.id == job }, "前提: 確認が動いている")
      }
      try setInterval(120)
      if job == "before" { now += 10 }
      check(job)
      XCTAssertEqual(try runs(of: job).map(\.status), [.succeeded, .skipped], job)
    }
  }

  /// 終わった直後の確認が失敗すると、比べる元は、実行の前の出力のまま残る。後で見つけたジョブ自身の変化を、
  /// 別の変化とみなすと、起動が際限なく続く。失敗は長く続くことがあるので、終わった直後のように急いで繰り返さない。
  func testTheJobsOwnChangeIsNotMistakenAfterTheCheckFollowingTheRunFails() throws {
    var now = Self.at("08:00")
    openRunner { now }
    for (kind, status) in [("skip", JobRunStatus.skipped), ("queue", .succeeded)] {
      let command = "test ! -e '\(path(kind + ".down"))' && cat '\(path(kind))'"
      try write("1", to: kind)
      try register(
        kind, ["triggers": [watch(["shell": command])], "concurrency": ["kind": kind]],
        steps: [Self.shell("a", "echo more >> '\(path(kind))'; touch '\(path(kind + ".down"))'")])
      check(kind)
      now += 60
      try write("2", to: kind)
      check(kind)
      _ = try settledRuns(of: kind)

      now += 10
      check(kind)
      now += 10
      runner.tick()
      XCTAssertFalse(runner.checks.keys.contains { $0.job.id == kind }, "\(kind): 間隔を待っていない")
      try FileManager.default.removeItem(atPath: path(kind + ".down"))
      now += 50
      check(kind)
      XCTAssertEqual(try settledRuns(of: kind).map(\.status), [.succeeded, status], kind)
      let trigger = TriggerAddress(job: JobStoreTests.key(kind), trigger: "w")
      XCTAssertEqual(
        runner.eventTriggers[trigger]?.state.repeats?.count, kind == "queue" ? 1 : nil,
        "\(kind): 続いた回数")
      try runner.setEnabled(false, trigger.job)
    }
  }

  /// 起動したジョブが目印のファイルを消し、次に置かれるのを待つ使い方。`succeeded` は失敗した回とも比べるので、
  /// 消した後の確認が、次の比べる元になる。
  func testAFileConsumedByTheJobStartsItAgainWhenItReappears() throws {
    var now = Self.at("08:00")
    openRunner { now }
    try register(
      "job", ["triggers": [watch(["on": "succeeded"])]],
      steps: [Self.shell("a", "rm '\(path("value"))'")])
    check()
    for count in 1...2 {
      now += 60
      try write("1")
      check()
      XCTAssertEqual(
        try settledRuns(of: "job").map(\.status), Array(repeating: .succeeded, count: count))
      now += 10
      check()
    }
  }

  /// コマンドを変えると、前回の結果は残らない。実行の直後でも、新しいコマンドの最初の成功で起動する。
  func testTheFirstSuccessOfAChangedCommandStartsTheJobRightAfterARun() throws {
    openRunner { Self.at("08:00") }
    for (count, command) in ["true", "true; true"].enumerated() {
      try register(
        "job", ["triggers": [watch(["shell": command, "on": "succeeded"])]],
        steps: [Self.shell("a", "true")])
      check()
      XCTAssertEqual(
        try settledRuns(of: "job").map(\.status), Array(repeating: .succeeded, count: count + 1))
    }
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
