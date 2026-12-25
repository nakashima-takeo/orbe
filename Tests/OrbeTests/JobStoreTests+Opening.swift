import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 裏で開いている間の workspace の削除と、保存した定義を読めないとき。
extension JobStoreTests {
  // MARK: - 開き終わるまでの workspace の削除

  /// 削除する workspace と残す workspace に、同じ ID のジョブを 1 つずつ登録して閉じる。
  private func seedTwoWorkspaces() throws -> (removed: UUID, kept: UUID) {
    let store = openStore()
    defer { store.close() }
    let workspaces = (removed: UUID(), kept: UUID())
    for workspace in [workspaces.removed, workspaces.kept] {
      _ = try store.setJob(Self.define("job"), in: workspace, basedOn: nil, now: Self.base)
    }
    return workspaces
  }

  /// 開き終わるのを待っていた処理は、削除された workspace のジョブを見ない。
  func testJobsOfAWorkspaceRemovedWhileOpeningAreGoneBeforeAnyoneReads() throws {
    let (removed, kept) = try seedTwoWorkspaces()
    let store = JobStore.open(now: Self.base)
    var seen: [UUID]?
    store.whenSettled { seen = (try? store.jobs().map(\.key.workspace)) ?? [] }

    try store.deleteJobs(in: removed, now: Self.base)

    pumpMain(until: { seen != nil }, "ジョブ DB が開き終わらない")
    XCTAssertEqual(seen, [kept])
  }

  /// 開き終わる前に終了しても、削除された workspace のジョブは残らない。
  func testClosingWhileOpeningStillDeletesTheJobsOfARemovedWorkspace() throws {
    let (removed, kept) = try seedTwoWorkspaces()
    let store = JobStore.open(now: Self.base)
    try store.deleteJobs(in: removed, now: Self.base)

    store.close()

    XCTAssertEqual(try openStore().jobs().map(\.key.workspace), [kept])
  }

  // MARK: - 読めない定義

  /// 定義が今の検証を通らないときは、そのジョブだけを読めない理由つきで返し、直した定義で書き換えられる。終わった実行の状態とログも読める。
  func testAnUnreadableDefinitionAffectsOnlyItselfAndCanBeReplaced() throws {
    let store = openStore()
    let (good, bad) = (try Self.define("good"), try Self.define("bad"))
    for job in [good, bad] { try register(job, in: store) }
    _ = try store.setCalendar(Self.calendar("jp"), basedOn: nil, now: Self.base)
    var runner = StoredJobRunner(store, now: Self.base)
    let run = try runner.start(bad)
    try runner.finish(run, "a", StepAttemptEnd(succeeded: false, reason: "exit 1"))
    store.close()
    let broken = #"{"id":"bad","unknown":1}"#
    try rewriteDatabase(
      """
      UPDATE jobs SET definition_json = '\(broken)' WHERE id = 'bad';
      UPDATE runs SET definition_json = '\(broken)';
      UPDATE calendars SET definition_json = '\(broken)';
      """)

    let reopened = openStore()

    let jobs = try reopened.jobs()
    XCTAssertEqual(jobs.map(\.key.id), ["bad", "good"])
    XCTAssertThrowsError(try jobs[0].definition.get())
    XCTAssertEqual(jobs[0].json, broken)
    XCTAssertEqual(jobs[1].definition, .success(good))
    XCTAssertThrowsError(try XCTUnwrap(reopened.calendars().first).definition.get())
    let ended = try XCTUnwrap(reopened.run(run))
    XCTAssertThrowsError(try ended.run.get())
    XCTAssertEqual(ended.status, .failed)
    XCTAssertEqual(ended.endedAt, Self.base)
    XCTAssertEqual(
      try reopened.attempts(of: StepAddress(run: run, step: "a")).map(\.end?.reason), ["exit 1"])
    _ = try reopened.setJob(bad, in: Self.workspace, basedOn: jobs[0].version, now: Self.base)
    XCTAssertEqual(try reopened.jobs()[0].definition, .success(bad))
  }

  /// 続けられない実行と、そこから呼ばれた実行だけが、理由の付いた中断で終わる。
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
    for run in try [parent, child].map({ try XCTUnwrap(reopened.run($0)) }) {
      XCTAssertEqual(run.status, .cancelled)
      XCTAssertEqual(run.endedAt, Self.hours(1))
      XCTAssertNotNil(run.reason)
    }
    let called = try XCTUnwrap(reopened.run(child)).run.get()
    XCTAssertEqual(called.status, .cancelled, "読み戻した実行も、中断で終わっている")
    let log = try reopened.attempts(of: StepAddress(run: child, step: "a"))
    XCTAssertEqual(log.map(\.end?.succeeded), [false], "動かした記録にも終わりが付く")
  }
}
