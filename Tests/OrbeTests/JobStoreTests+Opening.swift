import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

extension JobStoreTests {

  private func seedTwoWorkspaces() throws -> (removed: UUID, kept: UUID) {
    let store = openStore()
    defer { store.close() }
    let workspaces = (removed: UUID(), kept: UUID())
    for workspace in [workspaces.removed, workspaces.kept] {
      _ = try store.setJob(Self.define("job"), in: workspace, basedOn: nil, now: Self.base)
    }
    return workspaces
  }

  func testJobsOfAWorkspaceRemovedWhileOpeningAreGoneBeforeAnyoneReads() throws {
    let (removed, kept) = try seedTwoWorkspaces()
    let store = JobStore.open(now: Self.base)
    var seen: [UUID]?
    store.whenSettled { seen = (try? store.jobs().map(\.key.workspace)) ?? [] }

    try store.deleteJobs(in: removed, now: Self.base)

    pumpMain(until: { seen != nil }, "ジョブ DB が開き終わらない")
    XCTAssertEqual(seen, [kept])
  }

  func testClosingWhileOpeningStillDeletesTheJobsOfARemovedWorkspace() throws {
    let (removed, kept) = try seedTwoWorkspaces()
    let store = JobStore.open(now: Self.base)
    try store.deleteJobs(in: removed, now: Self.base)

    store.close()

    XCTAssertEqual(try openStore().jobs().map(\.key.workspace), [kept])
  }

  func testADatabaseWrittenBeforeStepsHadAnEffortKeepsItsJobsAndHistory() throws {
    let store = openStore()
    let job = try Self.define("job")
    let key = try register(job, in: store)
    var runner = StoredJobRunner(store, now: Self.base)
    let run = try runner.start(job)
    try runner.finish(run, "a", StepAttemptEnd(succeeded: false, reason: "exit 1"))
    store.close()
    try rewriteDatabase(Self.withoutConditionErrorTimes + "PRAGMA user_version = 1")

    let migrated = openStore()

    XCTAssertEqual(try migrated.jobs().map(\.definition), [.success(job)])
    XCTAssertEqual(try XCTUnwrap(migrated.run(run)).status, .failed)
    XCTAssertEqual(
      try migrated.attempts(of: StepAddress(run: run, step: "a")).map(\.reason), ["exit 1"])
    let step: JobFields = [
      "id": "a", "kind": "harness", "prompt": "x", "cli": "claude", "model": "opus",
      "effort": "high",
    ]
    let updated = try Self.define("job", steps: [step])
    let version = try XCTUnwrap(migrated.jobs().first).version
    _ = try migrated.setJob(updated, in: key.workspace, basedOn: version, now: Self.base)
    migrated.close()
    XCTAssertEqual(try openStore().jobs().map(\.definition), [.success(updated)])
    let db = try SQLiteDatabase(url: jobsFolder().appendingPathComponent("db.sqlite"))
    let written = try XCTUnwrap(db.select("PRAGMA user_version", []) { $0.int(at: 0) }.first)
    XCTAssertGreaterThan(written, 1, "effort を読めない版の Orbe には開かせない")
  }

  func testV1MigrationPreservesJobsAndRunSnapshotsAndIsolatesUnreadableDefinitions() throws {
    let store = openStore()
    let ratio = NSDecimalNumber(string: "0.1234567890123456789")
    let good = try Self.define(
      "good", ["params": ["ratio": ["type": "number", "default": ratio]]],
      steps: [
        Self.command("prepare", ["env": ["role": "local"]]),
        JobRunnerTests.agent("a", "確認", ["agent": "reviewer"]),
        JobRunnerTests.agent("b", "記録", ["agent": "writer"]),
      ])
    let bad = try Self.define("bad")
    let unchanged = """
      {"id": "plain", "steps": [{"kind": "command", "id": "a", "shell": "true"}]}
      """
    for job in [good, bad, try JobDefinition(json: Data(unchanged.utf8))] {
      try register(job, in: store)
    }
    _ = try store.setCalendar(Self.calendar("jp"), basedOn: nil, now: Self.base)
    var runner = StoredJobRunner(store, now: Self.base)
    let savedRun = try runner.start(good)
    let updated = try Self.define(
      "good", steps: [JobRunnerTests.agent("a", "再確認", ["agent": "editor"])])
    let run = try runner.start(bad)
    try runner.finish(run, "a", StepAttemptEnd(succeeded: false, reason: "exit 1"))
    store.close()
    let broken = "{"
    let updatedV1 = """
      {"id":"good","steps":[{"id":"a","kind":"harness","prompt":"再確認","role":"editor"}]}
      """
    try rewriteDatabase(
      Self.withoutConditionErrorTimes + """
        PRAGMA user_version = 1;
        UPDATE jobs SET definition_json = '\(updatedV1)' WHERE id = 'good';
        UPDATE jobs SET definition_json = '\(unchanged)' WHERE id = 'plain';
        UPDATE runs SET definition_json = replace(definition_json, '"agent"', '"role"');
        UPDATE jobs SET definition_json = '\(broken)' WHERE id = 'bad';
        UPDATE runs SET definition_json = '\(broken)' WHERE job_id = 'bad';
        UPDATE calendars SET definition_json = '\(broken)';
        """)

    let reopened = openStore()

    let jobs = try reopened.jobs()
    XCTAssertEqual(jobs.map(\.key.id), ["bad", "good", "plain"])
    XCTAssertEqual(jobs.last?.json, unchanged)
    XCTAssertThrowsError(try jobs[0].definition.get())
    XCTAssertEqual(jobs[0].json, broken)
    XCTAssertEqual(jobs[1].definition, .success(updated))
    XCTAssertEqual(try XCTUnwrap(reopened.run(savedRun)).run.get().definition, good)
    XCTAssertThrowsError(try XCTUnwrap(reopened.calendars().first).definition.get())
    let ended = try XCTUnwrap(reopened.run(run))
    XCTAssertThrowsError(try ended.run.get())
    XCTAssertEqual(ended.status, .failed)
    XCTAssertEqual(try reopened.summary(of: run).endedAt, Self.base)
    XCTAssertEqual(
      try reopened.attempts(of: StepAddress(run: run, step: "a")).map(\.reason), ["exit 1"])
    _ = try reopened.setJob(bad, in: Self.workspace, basedOn: jobs[0].version, now: Self.base)
    XCTAssertEqual(try reopened.jobs()[0].definition, .success(bad))
  }

  // 版 3 までの Orbe が作った `triggers` の形。
  private static let withoutConditionErrorTimes = """
    PRAGMA foreign_keys = OFF;
    CREATE TABLE previous (
      job_number INTEGER NOT NULL REFERENCES jobs(number) ON DELETE CASCADE,
      id TEXT NOT NULL CHECK (length(id) > 0),
      kind TEXT NOT NULL,
      evaluated_at INTEGER NOT NULL,
      stopped_at INTEGER,
      stop_reason TEXT,
      launched_at INTEGER,
      pending_json TEXT,
      repeat_count INTEGER,
      repeat_since INTEGER,
      condition_error TEXT,
      checked_at INTEGER,
      check_json TEXT,
      PRIMARY KEY (job_number, id),
      CHECK ((stopped_at IS NULL) = (stop_reason IS NULL)),
      CHECK ((repeat_count IS NULL) = (repeat_since IS NULL)),
      CHECK ((checked_at IS NULL) = (check_json IS NULL))
    ) STRICT;
    INSERT INTO previous SELECT job_number, id, kind, evaluated_at, stopped_at, stop_reason,
      launched_at, pending_json, repeat_count, repeat_since, condition_error, checked_at, check_json
      FROM triggers;
    DROP TABLE triggers;
    ALTER TABLE previous RENAME TO triggers;

    """

  func testProblemsSavedWithoutTheirTimeGetOneWhenOpened() throws {
    let store = openStore()
    let key = try register(
      Self.define("job", ["triggers": ["good", "bad"].map { Self.event($0) }]), in: store)
    store.close()
    let check = #"{"folder":"/a","succeeded":false,"failures":5,"isFollowedByRun":false}"#
    try rewriteDatabase(
      Self.withoutConditionErrorTimes + """
        PRAGMA user_version = 3;
        UPDATE triggers SET condition_error = 'cannot compare',
          checked_at = \(Int(Self.base.timeIntervalSince1970 * 1000)), check_json = '\(check)'
          WHERE id = 'bad';
        """)
    let openedAt = Date()

    let migrated = openStore()

    let states = try migrated.eventStates(of: key)
    XCTAssertEqual(states["good"], EventTriggerState())
    let problems = try XCTUnwrap(states["bad"]).datedProblems
    XCTAssertEqual(problems.map(\.problem), [.check, .condition(reason: "cannot compare")])
    XCTAssertEqual(problems[0].since, Self.base)
    XCTAssertEqual(problems[1].since.timeIntervalSince(openedAt), 0, accuracy: 60)
  }

  func testUnreadableActiveRunsAreCancelledTogetherWithTheRunsTheyCalled() throws {
    let store = openStore()
    let caller = try Self.define(
      "caller", steps: [["id": "call", "kind": "subjob", "job": "callee"]])
    let callee = try Self.define(
      "callee", steps: [Self.command("a"), Self.command("b", ["dependsOn": ["a"]])])
    for job in [caller, callee] { try register(job, in: store) }
    var runner = StoredJobRunner(store, now: Self.base)
    let parent = try runner.start(caller)
    let child = try runner.start(callee, calledBy: StepAddress(run: parent, step: "call"))
    let independent = try runner.start(callee)
    store.close()
    try rewriteDatabase("UPDATE runs SET definition_json = '{}' WHERE job_id = 'caller'")
    let reopened = openStore()

    let unfinished = try reopened.unfinishedRuns()
    XCTAssertEqual(unfinished.readable.map(\.id), [independent])
    try reopened.save(JobStateChanges(unreadableRuns: unfinished.unreadable), now: Self.hours(1))

    XCTAssertEqual(try reopened.unfinishedRuns().unreadable, [:])
    for run in try [parent, child].map({ try reopened.summary(of: $0) }) {
      XCTAssertEqual(run.status, .cancelled)
      XCTAssertEqual(run.endedAt, Self.hours(1))
      XCTAssertNotNil(run.reason)
    }
    let called = try XCTUnwrap(reopened.run(child)).run.get()
    XCTAssertEqual(called.status, .cancelled, "読み戻した実行も、中断で終わっている")
    let log = try reopened.attempts(of: StepAddress(run: child, step: "a"))
    XCTAssertEqual(log.map(\.succeeded), [false], "動かした記録にも終わりが付く")
  }
}
