import Foundation
import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// イベントとほかのジョブの完了による起動。
///
/// 壊れると何が起きるか: イベントを送ったのにジョブが動かず、送った側は気づかない。ビルドの後に続くはずのデプロイが、Orbe の強制終了で失われるか、
/// 2 度動く。
extension JobRunnerTests {
  static func event(_ fields: JobFields = [:]) -> JobFields {
    ["id": "e", "kind": "customEvent", "event": "pushed"].merging(fields) { $1 }
  }

  static func completion(_ job: String, _ fields: JobFields = [:]) -> JobFields {
    ["id": "after", "kind": "jobCompleted", "job": job].merging(fields) { $1 }
  }

  func emit(
    _ payload: JSONValue = .null, event: String = "pushed", in workspace: UUID = workspace
  ) throws -> [String: EventOutcome] {
    Dictionary(
      uniqueKeysWithValues: try runner.emit(event, payload: payload, in: workspace).map {
        ($0.trigger.job.id, $0.outcome)
      })
  }

  /// ジョブの実行。受け付けた順に並ぶ。
  func runs(of job: String) throws -> [JobRun] {
    let ids = try runner.store.perform {
      try $0.db.select(
        "SELECT id FROM runs WHERE job_id = ?1 ORDER BY position", [.text(job)]
      ) { try $0.requiredUUID(at: 0) }
    }
    return try ids.map { try stored($0) }
  }

  func settledRuns(of job: String) throws -> [JobRun] {
    pumpMain(until: { (try? runner.store.activeRuns().isEmpty) == true }, "実行が終わらない")
    return try runs(of: job)
  }

  // MARK: - イベント

  func testAnEventStartsTheJobsOfItsWorkspaceWithThePayload() throws {
    let other = UUID()
    folders[other] = path("")
    openRunner()
    let steps = [Self.shell("a", "echo \"$B\"", ["env": ["B": "{{trigger.payload.branch}}"]])]
    let main = Self.event(["when": "trigger.payload.branch == 'main'"])
    try register("deploy", ["triggers": [main]], steps: steps)
    try register("log", ["triggers": [Self.event()]], steps: steps)
    try register("idle", ["triggers": [Self.event(["event": "tagged"])]], steps: steps)
    try register("disabled", ["triggers": [Self.event()]], steps: steps)
    try runner.setEnabled(false, JobStoreTests.key("disabled"))
    try register("deploy", ["triggers": [main]], steps: steps, in: other)

    let outcomes = try emit(.object(["branch": .string("fix")]))

    XCTAssertEqual(outcomes["deploy"], .notMatched)
    XCTAssertEqual(outcomes.count, 2)
    let runs = try settledRuns(of: "log")
    XCTAssertEqual(outcomes["log"], runs.first.map { .accepted($0.id) })
    XCTAssertEqual(runs.first?.result("a")?.output, "fix")
    XCTAssertEqual(runs.first?.inputs.triggerKind, .customEvent)
    XCTAssertEqual(try self.runs(of: "deploy"), [])
  }

  func testEventsDuringARunFollowTheConcurrency() throws {
    openRunner()
    let gate = try CommandGate()
    let steps = [Self.shell("a", gate.wait)]
    try register("skip", ["triggers": [Self.event()]], steps: steps)
    try register(
      "queue", ["triggers": [Self.event()], "concurrency": ["kind": "queue"]], steps: steps)

    for _ in 0..<3 { _ = try emit() }
    try gate.open()

    XCTAssertEqual(try settledRuns(of: "skip").map(\.status), [.succeeded, .skipped, .skipped])
    XCTAssertEqual(
      try settledRuns(of: "queue").map(\.status), [.succeeded, .succeeded, .succeeded])
  }

  /// 待っているできごとは、Orbe を起動し直しても 1 回だけ起動する。
  func testAWaitingEventStartsAfterRestart() throws {
    var now = Self.at("08:00")
    openRunner { now }
    try register(
      "job", ["triggers": [Self.event(["debounceSeconds": 60])]], steps: [Self.shell("a", "true")])
    XCTAssertEqual(try emit(.number(1))["job"], .pending)
    XCTAssertEqual(try emit(.number(2))["job"], .pending)
    runner.close()

    now = Self.at("08:02")
    openRunner { now }
    pumpMain(until: { (try? self.runs(of: "job").count) == 1 }, "待っていた分が起動しない")
    XCTAssertEqual(try settledRuns(of: "job").map(\.inputs.payload), [.number(2)])
    runner.close()
    openRunner { now }
    runner.tick()
    XCTAssertEqual(try runs(of: "job").count, 1)
  }

  func testAWaitingEventStartsWithoutAnyOtherEvent() throws {
    openRunner()
    try register(
      "job", ["triggers": [Self.event(["debounceSeconds": 1])]], steps: [Self.shell("a", "true")])
    XCTAssertEqual(try emit()["job"], .pending)

    pumpMain(until: { (try? self.runs(of: "job").count) == 1 }, "待ち終えても起動しない")
  }

  /// 起動した実行と、待ち終えたことの、どちらか一方だけが残ると、同じできごとで 2 度起動するか、起動しないまま失われる。
  func testAWaitingEventThatCannotBeSavedStartsOnceItCan() throws {
    for table in ["runs", "triggers"] {
      var now = Self.at("08:00")
      openRunner(isTimed: true) { now }
      let job = "blocked-\(table)"
      try register(
        job, ["triggers": [Self.event(["debounceSeconds": 60])]], steps: [Self.shell("a", "true")])
      XCTAssertEqual(try emit()[job], .pending)
      let events = ["INSERT", "UPDATE"]
      for event in events {
        try execute(
          "CREATE TRIGGER block_\(event) BEFORE \(event) ON \(table)"
            + " BEGIN SELECT RAISE(ABORT, 'full'); END")
      }
      now = Self.at("08:01")

      runner.tick()
      clock.advance(by: JobRunner.saveRetryInterval)
      XCTAssertEqual(try runs(of: job), [], table)

      for event in events { try execute("DROP TRIGGER block_\(event)") }
      clock.advance(by: JobRunner.saveRetryInterval)
      XCTAssertEqual(try settledRuns(of: job).map(\.status), [.succeeded], table)
      runner.close()
    }
  }

  func testAConditionErrorIsKeptInTheHistory() throws {
    openRunner()
    try register(
      "job", ["triggers": [Self.event(["when": "trigger.payload.n > 1"])]],
      steps: [Self.shell("a", "true")])

    guard case .failed(let id, let reason) = try emit(.object(["n": .string("x")]))["job"] else {
      return XCTFail("比べられない値で起動した")
    }

    let run = try XCTUnwrap(settledRuns(of: "job").first)
    XCTAssertEqual(run.id, id)
    XCTAssertEqual(run.status, .skipped)
    XCTAssertEqual(run.reason, reason)
    XCTAssertEqual(run.inputs.payload, .object(["n": .string("x")]))
  }

  /// カレンダーを書き換えると、ジョブを登録し直さなくても、次のイベントから従う。
  func testAnEventOnAClosedDayStartsNothing() throws {
    openRunner()
    let days = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]
    let calendar = try runner.setCalendar(
      JobStoreTests.calendar("jp", ["closedWeekdays": days]), basedOn: nil)
    try register(
      "job", ["triggers": [Self.event(["calendar": "jp"])]], steps: [Self.shell("a", "true")])
    XCTAssertEqual(try emit()["job"], .closed)
    XCTAssertEqual(try runs(of: "job"), [])

    _ = try runner.setCalendar(
      JobStoreTests.calendar("jp", ["closedWeekdays": [String]()]), basedOn: calendar)
    guard case .accepted = try emit()["job"] else { return XCTFail("営業日に起動しない") }
  }

  /// ほかのジョブを登録しても、起動の回数は 0 に戻らない。止めたことは Orbe を起動し直しても残り、有効にする操作で再開する。
  func testATriggerThatStartsTooOftenStopsUntilEnabled() throws {
    let now = Self.at("08:00")
    openRunner { now }
    try register(
      "job", ["triggers": [Self.event()], "concurrency": ["kind": "queue"]],
      steps: [Self.shell("a", "true", ["when": "trigger.payload == 1"])])
    for count in 0..<100 {
      if count == 50 { try register("other", steps: [Self.shell("a", "true")]) }
      _ = try emit()
    }

    let stopped = EventOutcome.stopped(reason: "started 100 times in 10 minutes")
    XCTAssertEqual(try emit()["job"], stopped)
    runner.close()
    openRunner { now }
    XCTAssertEqual(try emit()["job"], stopped)

    try runner.setEnabled(true, JobStoreTests.key("job"))
    guard case .accepted = try emit()["job"] else { return XCTFail("再開しない") }
  }

  func testAnEventIsRefusedWhenItCannotBeSaved() throws {
    openRunner()
    try register("job", ["triggers": [Self.event()]], steps: [Self.shell("a", "true")])
    try blockSaving()
    XCTAssertThrowsError(try emit())
    try unblockSaving()
    XCTAssertEqual(try settledRuns(of: "job"), [])
  }

  // MARK: - ほかのジョブの完了

  func testACompletionStartsTheJobsThatWaitForIt() throws {
    let other = UUID()
    folders[other] = path("")
    openRunner()
    let record = [Self.shell("a", "true")]
    try register(
      "build",
      steps: [Self.shell("a", "exit 1"), Self.shell("lint", "exit 1", ["allowFailure": true])])
    try register("parent", steps: [Self.subjob("s", "build")])
    try register(
      "failed", ["triggers": [Self.completion("build", ["on": "failed"])]], steps: record)
    try register("succeeded", ["triggers": [Self.completion("build")]], steps: record)
    try register(
      "remote",
      [
        "triggers": [
          Self.completion("build", ["on": "any", "workspaceId": Self.workspace.uuidString])
        ]
      ], steps: record, in: other)

    let build = try start("build")
    _ = try ended(build)
    _ = try settledRuns(of: "failed")
    _ = try ended(start("parent"))

    let runs = try settledRuns(of: "failed")
    XCTAssertEqual(runs.map(\.status), [.succeeded, .succeeded], "subjob で呼ばれた実行の終わりでも起動する")
    XCTAssertEqual(runs[0].inputs.payload, try stored(build).completionPayload)
    XCTAssertEqual(try self.runs(of: "remote").count, 2)
    XCTAssertEqual(try self.runs(of: "succeeded"), [])

    _ = try runner.forceSucceed(StepAddress(run: build, step: "a"))
    XCTAssertEqual(try settledRuns(of: "succeeded").count, 1)
    _ = try runner.forceSucceed(StepAddress(run: build, step: "lint"))
    XCTAssertEqual(try settledRuns(of: "succeeded").count, 1, "実行が成功のまま変わらない操作で起動した")
    XCTAssertEqual(try settledRuns(of: "failed").count, 2)
  }

  func testACancelledOrSkippedRunStartsNothing() throws {
    openRunner()
    let gate = try CommandGate()
    try register("build", ["triggers": [Self.event()]], steps: [Self.shell("a", gate.wait)])
    try register(
      "next", ["triggers": [Self.completion("build", ["on": "any"])]],
      steps: [Self.shell("a", "true")])
    let build = try start("build")
    guard case .skipped = try emit()["build"] else { return XCTFail("前提: 見送っている") }
    try runner.cancel(build)
    XCTAssertEqual(try ended(build).status, .cancelled)
    XCTAssertEqual(try runs(of: "next"), [])
  }

  /// 続きを保存できなければ、終わりも保存しない。終わりだけが残ると、続きを保存する前に強制終了したときに、続きが失われる。保存できたら 1 回だけ起動する。
  func testACompletionIsSavedOnlyTogetherWithTheRunItStarts() throws {
    openRunner(isTimed: true)
    let gate = try CommandGate()
    try register("build", steps: [Self.shell("a", "touch '\(path("started"))'; \(gate.wait)")])
    try register(
      "next", ["triggers": [Self.completion("build")]], steps: [Self.shell("a", "true")])
    let build = try start("build")
    awaitFile("started")
    try execute(
      "CREATE TRIGGER full BEFORE INSERT ON runs WHEN NEW.job_id = 'next'"
        + " BEGIN SELECT RAISE(ABORT, 'full'); END")
    try gate.open()
    pumpMain(until: { runner.isUnsaved }, "前提: 終わりを保存できていない")
    XCTAssertEqual(try stored(build).status, .running)

    try execute("DROP TRIGGER full")
    clock.advance(by: JobRunner.saveRetryInterval)
    XCTAssertEqual(try ended(build).status, .succeeded)
    XCTAssertEqual(try settledRuns(of: "next").map(\.status), [.succeeded])
  }

  /// Orbe を起動した直後に終わりが決まる実行も、続きを起動する。
  func testAWaitThatExpiredWhileOrbeWasClosedStartsTheNextJob() throws {
    var now = Self.at("08:00")
    openRunner { now }
    let gate = try CommandGate()
    try register(
      "build", ["concurrency": ["kind": "queue"], "waitTimeoutSeconds": 60],
      steps: [Self.shell("a", gate.wait)])
    try register(
      "next", ["triggers": [Self.completion("build", ["on": "failed"])]],
      steps: [Self.shell("a", "true")])
    let (_, waiting) = (try start("build"), try start("build"))
    runner.close()

    now += 120
    openRunner { now }

    XCTAssertEqual(try ended(waiting).status, .failed)
    XCTAssertEqual(
      try settledRuns(of: "next").map(\.inputs.payload), [try stored(waiting).completionPayload])
  }

  /// 終了を始める直前に成功で終わっていた実行の続きは、次に Orbe を起動したときに始める。
  func testACompletionWhileQuittingStartsAfterRestart() throws {
    openRunner()
    let gate = try CommandGate()
    try register("build", steps: [Self.shell("a", "\(record("$$", in: "pid")); \(gate.wait)")])
    try register(
      "next", ["triggers": [Self.completion("build")]], steps: [Self.shell("a", "true")])
    let build = try start("build")
    awaitFile("pid")
    let command = try pid(in: "pid")
    try gate.open()
    // メインスレッドを進めずに待つので、コマンドの終わりは、Orbe の終了を始めた後に届く。
    let deadline = Date() + 10
    while kill(command, 0) == 0, Date() < deadline { usleep(1_000) }

    _ = runner.beginShutdown()
    XCTAssertEqual(try ended(build).status, .succeeded)
    XCTAssertEqual(try runs(of: "next").map(\.status), [.queued])
    runner.close()

    openRunner()
    XCTAssertEqual(try settledRuns(of: "next").map(\.status), [.succeeded])
  }
}
