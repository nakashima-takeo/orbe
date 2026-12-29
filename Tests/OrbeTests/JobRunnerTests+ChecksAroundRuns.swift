import Foundation
import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

extension JobRunnerTests {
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

  func testRepeatedStartsAreCountedAcrossReopening() throws {
    try repeatUntilStopped(reopeningAt: 4)
  }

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
