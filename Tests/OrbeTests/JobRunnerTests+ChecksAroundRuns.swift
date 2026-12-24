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
    XCTAssertEqual(
      try runs(of: "job").last?.reason, "the change may have been made by the job's own run")
    now += 60
    check()
    XCTAssertEqual(try runs(of: "job").count, 2)
  }

  /// 監視コマンドが対象を読んだ後に実行が加えた変化は、その実行がコマンドより先に終わっていても、次の確認で見つかる。
  func testAChangeByARunThatEndsDuringACheckDoesNotStartTheJobAgain() throws {
    var now = Self.at("08:00")
    openRunner { now }
    let gate = try CommandGate()
    try write("1")
    let command = "cat '\(path("value"))'; touch '\(path("read"))'; \(gate.wait)"
    try register(
      "job", ["triggers": [watch(["shell": command])]],
      steps: [Self.shell("a", "echo more >> '\(path("value"))'")])
    awaitFile("read")
    XCTAssertEqual(try ended(start("job")).status, .succeeded)
    XCTAssertFalse(runner.checks.isEmpty, "前提: 監視コマンドが動いている")
    try gate.open()
    pumpMain(until: { runner.checks.isEmpty }, "監視コマンドが終わらない")

    now += 10
    check()
    XCTAssertEqual(try runs(of: "job").map(\.status), [.succeeded, .skipped])
  }

  /// `skip` のジョブでも、Orbe が終了していた間のほかの人の変更を見落とさないように、開き直した後の変化では起動する。ジョブ自身による
  /// ものかもしれないので、続いた回数に数える。
  func testAChangeFoundAfterReopeningStartsTheJobAndIsCountedAsARepeat() throws {
    var now = Self.at("08:00")
    openRunner { now }
    try write("1")
    try register(
      "job", ["triggers": [watch()]], steps: [Self.shell("a", "echo more >> '\(path("value"))'")])
    check()
    try write("2")
    for count in 1...3 {
      now += 60
      check()
      XCTAssertEqual(
        try settledRuns(of: "job").map(\.status), Array(repeating: .succeeded, count: count))
      XCTAssertEqual(
        try runner.eventStates(of: Self.watched.job)["w"]?.repeats?.count,
        count == 1 ? nil : count - 1)
      runner.close()
      openRunner { now }
    }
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

  /// 前回の結果が無い間に終わった実行は、最初の成功での起動を妨げない。最初の結果は変化ではないので、実行によるものかを問わない。
  func testARunDuringTheFirstCheckDoesNotUseUpTheFirstSuccess() throws {
    openRunner { Self.at("08:00") }
    for job in ["kept", "fixed"] {
      let gate = try CommandGate(job)
      let setCommand = { [self] (command: String) in
        try register(
          job, ["triggers": [watch(["shell": command, "on": "succeeded"])]],
          steps: [Self.shell("a", "true")])
      }
      try setCommand(gate.wait)
      XCTAssertEqual(try ended(start(job)).status, .succeeded)
      let trigger = TriggerAddress(job: JobStoreTests.key(job), trigger: "w")
      XCTAssertNil(runner.eventTriggers[trigger]?.state.lastCheck, "前提: 最初の結果が出ていない")

      if job == "kept" { try gate.open() } else { try setCommand("true") }
      check(job)
      XCTAssertEqual(try settledRuns(of: job).map(\.status), [.succeeded, .succeeded], job)
    }
  }

  func testARunByAnotherKindOfTriggerDoesNotUseUpTheFirstSuccess() throws {
    openRunner { Self.at("08:00") }
    let steps = [Self.shell("a", "true")]
    try register("job", ["triggers": [Self.event(["id": "w"])]], steps: steps)
    _ = try emit()
    _ = try settledRuns(of: "job")

    try register(
      "job", ["triggers": [watch(["shell": "true", "on": "succeeded"])]], steps: steps)
    check()
    XCTAssertEqual(try settledRuns(of: "job").map(\.status), [.succeeded, .succeeded])
  }

  /// 時間帯の外で確かめると、最初の成功が、起動しないまま前回の結果になる。
  func testARunOutsideTheHoursDoesNotUseUpTheFirstSuccess() throws {
    var now = Self.at("20:00")
    openRunner { now }
    let trigger = watch([
      "shell": "true", "on": "succeeded", "activeHours": ["from": "09:00", "to": "18:00"],
    ])
    try register("job", ["triggers": [trigger]], steps: [Self.shell("a", "true")])
    XCTAssertEqual(try ended(start("job")).status, .succeeded)

    now = Self.at("33:00")
    check()
    XCTAssertEqual(try settledRuns(of: "job").map(\.status), [.succeeded, .succeeded])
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
    try repeatUntilStopped()
  }

  /// 0 から数え直すと、Orbe を起動し直すたびに、止まるまでの起動が増える。
  func testRepeatedStartsAreCountedAcrossReopening() throws {
    try repeatUntilStopped(reopeningAt: 4)
  }

  /// 監視している対象を自分で変えるジョブが止まるまで進める。`reopeningAt` 回目に起動した実行が終わった所で、開き直す。
  private func repeatUntilStopped(
    reopeningAt reopened: Int? = nil, file: StaticString = #filePath, line: UInt = #line
  ) throws {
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
      if try settledRuns(of: "job").count == reopened {
        runner.close()
        openRunner { now }
      }
    }
    XCTAssertEqual(
      try runner.eventStates(of: Self.watched.job)["w"]?.stop?.reason,
      "started 10 times in a row because of changes made during its own runs", file: file,
      line: line)
    XCTAssertEqual(
      try runs(of: "job").count, 11, "最初の 1 回は、利用者の変更による起動", file: file, line: line)
  }
}
