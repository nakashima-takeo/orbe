import OrbeJobCore
import OrbeTestSupport
import SQLite3
import XCTest

@testable import Orbe

@MainActor
final class JobStoreTests: OrbeTestCase {
  nonisolated static let base = Date(timeIntervalSince1970: 1_800_000_000)
  nonisolated static let workspace = UUID(uuidString: "11111111-1111-4111-8111-111111111111")!

  static func hours(_ hours: Double) -> Date { base.addingTimeInterval(hours * 3600) }

  static func key(_ job: String) -> JobKey { JobKey(workspace: workspace, id: job) }

  func openStore(now: Date = base, onFault: ((String) -> Void)? = nil) -> JobStore {
    let store = JobStore.open(now: now, onFault: onFault)
    var isSettled = false
    store.whenSettled { isSettled = true }
    pumpMain(until: { isSettled }, "ジョブ DB が開き終わらない")
    return store
  }

  @discardableResult
  func register(
    _ job: JobDefinition, in store: JobStore, at now: Date = base
  ) throws -> JobKey {
    _ = try store.setJob(job, in: Self.workspace, basedOn: nil, now: now)
    return Self.key(job.id)
  }

  func rewriteDatabase(_ sql: String) throws {
    try SQLiteDatabase(url: jobsFolder().appendingPathComponent("db.sqlite")).exec(sql)
  }

  func testDefinitionsAndPlannedRunChangesComeBackAfterReopening() throws {
    let store = openStore()
    let calendar = try Self.calendar("jp")
    let nightly = try Self.define(
      "nightly", ["triggers": [Self.schedule("night", calendar: "jp"), Self.event("pushed")]])
    let paused = try Self.define("paused")
    _ = try store.setCalendar(calendar, basedOn: nil, now: Self.base)
    let port = try store.setResource("port", capacity: 2, basedOn: nil)
    let key = try register(nightly, in: store)
    try store.setEnabled(false, register(paused, in: store), now: Self.base)
    let night = TriggerAddress(job: key, trigger: "night")
    let planned = Dictionary(
      uniqueKeysWithValues: [
        PlannedRun(scheduledAt: Self.hours(2), status: .held, movedTo: Self.hours(9)),
        PlannedRun(scheduledAt: Self.hours(3), movedTo: Self.hours(4)),
        PlannedRun(scheduledAt: Self.hours(5), status: .skipped),
        PlannedRun(scheduledAt: Self.hours(6), status: .started),
      ].map { (PlannedRunKey(trigger: night, scheduledAt: $0.scheduledAt), $0) })
    try store.save(
      JobStateChanges(plannedRuns: planned, evaluations: [night: Self.hours(1)]), now: Self.base)
    store.close()

    let reopened = openStore()

    XCTAssertEqual(try reopened.calendars().map(\.definition), [.success(calendar)])
    XCTAssertEqual(
      try reopened.resources(), [StoredResource(name: "port", version: port, capacity: 2)])
    XCTAssertEqual(try reopened.jobs().map(\.definition), [.success(nightly), .success(paused)])
    XCTAssertEqual(try reopened.jobs().map(\.isEnabled), [true, false])
    XCTAssertEqual(try reopened.plannedRuns(of: key), planned)
    XCTAssertEqual(
      try reopened.evaluations(of: key), ["night": Self.hours(1), "pushed": Self.base])
  }

  func testActiveRunsAndTheirLogsComeBackAfterReopening() throws {
    let store = openStore()
    let build = try Self.define(
      "build",
      [
        "concurrency": ["kind": "queue"],
        "params": ["deep": ["type": "object", "default": JobFields()], "n": ["type": "number"]],
      ],
      steps: [
        Self.command("ended"), Self.command("forced", ["dependsOn": ["ended"]]),
        Self.command("held", ["dependsOn": ["ended"]]),
        Self.command("running", ["dependsOn": ["ended"], "resources": ["port"]]),
        Self.command("waiting", ["dependsOn": ["ended"], "resources": ["port"]]),
      ])
    let caller = try Self.define("caller", steps: [["id": "call", "kind": "subjob", "job": "ask"]])
    let ask = try Self.define(
      "ask", steps: [Self.command("asking"), Self.command("never", ["dependsOn": ["asking"]])])
    var deep = JSONValue.number(try XCTUnwrap(Decimal(string: "12345678901234567890.123456789")))
    for _ in 0..<64 { deep = .array([deep]) }
    let payload = try JSONValue(json: Data(#"{"n":1e100,"s":"a\u0000b/é"}"#.utf8))

    var runner = StoredJobRunner(store, now: Self.base)
    let first = try runner.start(
      build,
      inputs: JobValues(
        params: ["deep": deep, "n": .number(3)], triggerID: "night", triggerKind: .schedule,
        payload: payload))
    let queued = try runner.start(build)
    try runner.operate(first) {
      try $0.forceSucceed("forced")
      try $0.hold("held")
    }
    runner.now = Self.hours(1)
    let end = StepAttemptEnd(
      succeeded: true, reason: "ok", exitCode: 0,
      output: StepOutput("a\u{0}b\nかな", isTruncated: true), errorOutput: StepOutput("warn"),
      json: payload)
    try runner.finish(first, "ended", end)
    let parent = try runner.start(caller)
    let child = try runner.start(ask, calledBy: StepAddress(run: parent, step: "call"))
    try runner.operate(child) { $0.setWaitingInput(true, "asking") }
    try runner.operate(parent) { try $0.cancel(reason: "stopped") }
    store.close()

    let reopened = openStore()

    let ids = [first, queued, parent, child]
    XCTAssertEqual(try reopened.unfinishedRuns().readable, runner.active.runs)
    XCTAssertEqual(runner.active.runs.map(\.id), ids, "受け付けた順")
    let restored = try ids.map { try reopened.summary(of: $0) }
    XCTAssertEqual(restored.map(\.status), [.running, .queued, .waitingInput, .waitingInput])
    XCTAssertEqual(
      restored.map(\.acceptedAt), [Self.base, Self.base, Self.hours(1), Self.hours(1)])
    XCTAssertEqual(restored.map(\.startedAt), [Self.base, nil, Self.hours(1), Self.hours(1)])
    XCTAssertEqual(
      try reopened.attempts(of: StepAddress(run: first, step: "ended")),
      [LoggedAttempt("ended", from: Self.base, to: Self.hours(1), end)])
  }

  func testParamsAreSavedAsTheJSONTheyAreGivenIn() throws {
    let store = openStore()
    let job = try Self.define("job", ["params": ["n": ["type": "number"], "s": JobFields()]])
    var runner = StoredJobRunner(store, now: Self.base)
    _ = try runner.start(
      job, inputs: JobValues(params: ["n": .number(3), "s": .string("x")], triggerKind: .manual))

    let saved = try store.perform {
      try $0.db.select("SELECT params_json FROM runs", []) { try $0.requiredText(at: 0) }
    }

    XCTAssertEqual(saved, [#"{"n":3,"s":"x"}"#])
  }

  func testOverwritingRequiresTheCurrentVersion() throws {
    let store = openStore()
    let job = try Self.define("job")
    let changedJob = try Self.define("job", ["name": "changed"])
    let calendar = try Self.calendar("jp")
    let changedCalendar = try JobCalendarDefinition(json: Data(#"{"id":"jp"}"#.utf8))
    let setJob = { try store.setJob($0, in: Self.workspace, basedOn: $1, now: Self.base) }
    let setCalendar = { try store.setCalendar($0, basedOn: $1, now: Self.base) }
    let setResource = { try store.setResource("port", capacity: $0, basedOn: $1) }

    func assertGuarded(
      _ name: String, create: (Int?) throws -> Int, change: (Int?) throws -> Int,
      delete: () throws -> Bool, stored: () throws -> [AnyHashable]
    ) throws {
      func assertRefused(_ base: Int?, current: Int?, _ set: (Int?) throws -> Int) {
        XCTAssertThrowsError(try set(base), name) {
          XCTAssertEqual($0 as? JobStoreError, .versionMismatch(current: current), name)
        }
      }
      assertRefused(1, current: nil, create)
      let first = try create(nil)
      let original = try stored()
      assertRefused(nil, current: first, change)
      XCTAssertEqual(try stored(), original, "\(name): 拒否したら変えない")

      let second = try change(first)
      let changed = try stored()
      XCTAssertNotEqual(changed, original, "\(name): 今の版なら書き換わる")
      assertRefused(first, current: second, create)
      XCTAssertEqual(try stored(), changed, "\(name): 拒否したら変えない")

      XCTAssertTrue(try delete(), name)
      let recreated = try create(nil)
      for stale in [first, second] { assertRefused(stale, current: recreated, change) }
      XCTAssertEqual(try stored(), original, "\(name): 登録し直したものは変わらない")
    }
    try assertGuarded(
      "ジョブ", create: { try setJob(job, $0) }, change: { try setJob(changedJob, $0) },
      delete: { try store.deleteJob(Self.key("job"), now: Self.base) },
      stored: { try store.jobs().map(\.json) })
    try assertGuarded(
      "カレンダー", create: { try setCalendar(calendar, $0) },
      change: { try setCalendar(changedCalendar, $0) }, delete: { try store.deleteCalendar("jp") },
      stored: { try store.calendars().map(\.json) })
    try assertGuarded(
      "リソース", create: { try setResource(1, $0) }, change: { try setResource(2, $0) },
      delete: { try store.deleteResource("port") },
      stored: { try store.resources().map(\.capacity) })
  }

  func testADisabledJobStaysDisabledWhenRewritten() throws {
    let store = openStore()
    let key = try register(Self.define("job"), in: store)
    let version = try store.jobs().map(\.version)
    try store.setEnabled(false, key, now: Self.base)
    XCTAssertEqual(try store.jobs().map(\.version), version, "有効と無効の切り替えでは、版は上がらない")

    _ = try store.setJob(
      Self.define("job", ["name": "changed"]), in: Self.workspace, basedOn: version.first,
      now: Self.base)

    XCTAssertEqual(try store.jobs().map(\.isEnabled), [false])
  }

  func testAResultWithoutTheEndOfItsLogIsRefusedAndNothingIsWritten() throws {
    let store = openStore()
    let job = try Self.define("job")
    try register(job, in: store)
    let run = JobRun(
      id: UUID(), workspace: Self.workspace, definition: job,
      inputs: JobValues(triggerKind: .manual))
    var active = ActiveJobRuns([run])
    let started = active.startReady(capacities: [:], now: Self.base)
    active.update(run.id) { $0.finish("a", .init(status: .succeeded, exitCode: 0)) }

    XCTAssertThrowsError(
      try store.save(
        JobStateChanges(runs: active.takeEnded(), attempts: started.map { .began($0) }),
        now: Self.base))

    XCTAssertNil(try store.run(run.id))
  }

  func testCorruptionWhileRunningStopsAllUseButARejectedWriteDoesNot() throws {
    var faults: [String] = []
    var store = openStore()
    let job = try Self.define("job")
    try register(job, in: store)
    let output = StepOutput(String(repeating: "x", count: 200_000))
    var runner = StoredJobRunner(store, now: Self.base)
    let runs = try (0..<20).map { _ in
      let run = try runner.start(job)
      try runner.finish(run, "a", StepAttemptEnd(succeeded: true, output: output))
      return run
    }
    store.close()
    store = openStore(onFault: { faults.append($0) })

    XCTAssertThrowsError(try store.setResource("port", capacity: 0, basedOn: nil)) { error in
      guard case .sqlite(let sqlite)? = error as? JobStoreError else {
        return XCTFail("SQLite の制約違反を識別できません \(error)")
      }
      XCTAssertEqual(sqlite.primaryCode, SQLITE_CONSTRAINT)
      XCTAssertEqual(String(describing: error), sqlite.description)
    }
    XCTAssertEqual(try store.jobs().count, 1, "書けなかっただけなら、使い続ける")

    let file = try jobsFolder().appendingPathComponent("db.sqlite")
    let handle = try FileHandle(forWritingTo: file)
    let size = try handle.seekToEnd()
    try handle.seek(toOffset: 8192)
    try handle.write(contentsOf: Data(repeating: 0x5A, count: Int(size) - 8192))
    try handle.close()
    XCTAssertThrowsError(
      try runs.forEach { _ = try store.attempts(of: StepAddress(run: $0, step: "a")) })

    XCTAssertFalse(store.isAvailable)
    XCTAssertThrowsError(try store.setResource("port", capacity: 1, basedOn: nil))
    XCTAssertEqual(faults.count, 1)
  }
}
