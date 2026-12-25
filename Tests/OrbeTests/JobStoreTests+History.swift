import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 履歴を残す範囲・削除・ステップのログ。
extension JobStoreTests {
  /// 中断で終わった実行。
  private func cancelledRun(of job: JobDefinition, stage: JobRun.Stage) throws -> JobRun {
    var run = JobRun(
      id: UUID(), workspace: Self.workspace, definition: job,
      inputs: JobValues(triggerKind: .manual), stage: stage)
    try run.cancel()
    return run
  }

  /// 始まった後に終わった実行を保存する。
  private func saveEndedRun(
    of job: JobDefinition, in store: JobStore, at now: Date
  ) throws -> UUID {
    let run = try cancelledRun(of: job, stage: .begun)
    try store.save(JobStateChanges(runs: [run]), now: now)
    return run.id
  }

  private func stored(_ runs: [UUID], in store: JobStore) throws -> [UUID] {
    try runs.filter { try store.run($0) != nil }
  }

  private func createArtifacts(of run: UUID, in store: JobStore) throws -> URL {
    let folder = try store.artifacts(of: run)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
  }

  // MARK: - 残す範囲

  /// 直近 100 回か 7 日以内のどちらかに入れば残る。どちらにも入らないものは、Orbe を起動したときに消す。直近かどうかは、受け付けた
  /// 順ではなく、終わった日時で決まる。
  func testOnlyRunsOutsideBothTheCountAndTheDaysAreDeleted() throws {
    let store = openStore()
    let (quiet, busy) = (try Self.define("quiet"), try Self.define("busy"))
    for job in [quiet, busy] { try register(job, in: store) }
    let now = Self.hours(60 * 24)
    let weekAgo = now.addingTimeInterval(-7 * 24 * 3600)
    // 最初に受け付け、最後に終わる。
    var runner = StoredJobRunner(store, now: Self.base.addingTimeInterval(-1))
    let last = try runner.start(quiet)
    let old = try (0..<101).map {
      try saveEndedRun(of: quiet, in: store, at: Self.base.addingTimeInterval(Double($0)))
    }
    runner.now = Self.base.addingTimeInterval(101)
    try runner.finish(last, "a", StepAttemptEnd(succeeded: true))
    let recent = try (-1..<101).map {
      try saveEndedRun(of: busy, in: store, at: weekAgo.addingTimeInterval(Double($0)))
    }
    store.close()

    let reopened = openStore(now: now)

    XCTAssertEqual(
      try stored(old + [last], in: reopened), Array(old.dropFirst(2)) + [last],
      "古くても、直近 100 回は残る")
    XCTAssertEqual(
      try stored(recent, in: reopened), Array(recent.dropFirst()), "100 回を超えても、7 日以内は残る")
  }

  /// 見送りや、始まる前の中断が続いても、動いた実行の履歴を押し出さない。残す範囲を外れた履歴は、ほかのジョブの実行が終わったときにも消す。
  func testRunsThatNeverStartedAreCountedSeparately() throws {
    let store = openStore()
    let (job, other) = (try Self.define("job"), try Self.define("other"))
    for job in [job, other] { try register(job, in: store) }
    var (ran, neverStarted): ([UUID], [UUID]) = ([], [])
    for second in 0..<101 {
      let now = Self.base.addingTimeInterval(Double(second))
      ran.append(try saveEndedRun(of: job, in: store, at: now))
      var dismissed = JobRun(
        id: UUID(), workspace: Self.workspace, definition: job,
        inputs: JobValues(triggerKind: .schedule))
      dismissed.dismiss(reason: "still running")
      let ended =
        try second.isMultiple(of: 2)
        ? dismissed : cancelledRun(of: job, stage: .waiting(since: nil))
      try store.save(JobStateChanges(runs: [ended]), now: now)
      neverStarted.append(ended.id)
    }

    _ = try saveEndedRun(of: other, in: store, at: Self.hours(60 * 24))

    XCTAssertEqual(try stored(ran, in: store), Array(ran.dropFirst()))
    XCTAssertEqual(try stored(neverStarted, in: store), Array(neverStarted.dropFirst()))
  }

  /// まとめて取り消した実行は、終わった日時がすべて同じになる。日時だけで古さを決めると、何件あっても消えない。
  func testOfRunsCancelledTogetherOnlyTheLatestHundredAreKept() throws {
    let store = openStore()
    let (job, other) = (try Self.define("job"), try Self.define("other"))
    for job in [job, other] { try register(job, in: store) }
    let ran = try saveEndedRun(of: job, in: store, at: Self.base)
    let cancelled = try (0..<103).map { _ in
      try cancelledRun(of: job, stage: .waiting(since: nil))
    }

    try store.save(JobStateChanges(runs: cancelled), now: Self.hours(30 * 24))
    XCTAssertEqual(try stored([ran], in: store), [ran], "取り消しが、動いた実行の履歴を押し出している")
    _ = try saveEndedRun(of: other, in: store, at: Self.hours(60 * 24))

    XCTAssertEqual(
      try stored([ran] + cancelled.map(\.id), in: store),
      [ran] + cancelled.dropFirst(3).map(\.id))
  }

  /// 呼ばれた実行は、呼ばれたジョブを削除しても残り、呼んだ実行と一緒に消える。
  func testACalledRunBelongsToTheHistoryOfItsCaller() throws {
    let store = openStore()
    let caller = try Self.define(
      "caller", steps: [["id": "call", "kind": "subjob", "job": "callee"]])
    let callee = try Self.define("callee")
    for job in [caller, callee] { try register(job, in: store) }
    var runner = StoredJobRunner(store, now: Self.base)
    let parent = try runner.start(caller)
    let child = try runner.start(callee, calledBy: StepAddress(run: parent, step: "call"))
    try runner.finish(child, "a", StepAttemptEnd(succeeded: true, exitCode: 0))

    XCTAssertTrue(try store.deleteJob(Self.key("callee"), now: Self.base))
    XCTAssertEqual(try stored([parent, child], in: store), [parent, child])

    XCTAssertTrue(try store.deleteJob(Self.key("caller"), now: Self.base))
    XCTAssertEqual(try stored([parent, child], in: store), [])
  }

  // MARK: - 削除

  /// 終わった実行は成果物ごとすぐに消え、動いている実行は、終わるまで残る。削除したジョブの実行は、同じ ID で登録し直したジョブの履歴には入らない。
  func testDeletingAJobKeepsOnlyItsActiveRunsUntilTheyEnd() throws {
    let store = openStore()
    let job = try Self.define("job")
    let key = try register(job, in: store)
    var runner = StoredJobRunner(store, now: Self.base)
    let ended = try runner.start(job)
    try runner.finish(ended, "a", StepAttemptEnd(succeeded: true))
    let artifacts = try createArtifacts(of: ended, in: store)
    let active = try runner.start(job)

    XCTAssertTrue(try store.deleteJob(key, now: Self.base))

    XCTAssertEqual(try store.jobs(), [])
    XCTAssertEqual(try stored([ended, active], in: store), [active])
    pumpMain(until: { !FileManager.default.fileExists(atPath: artifacts.path) }, "成果物が残っている")

    try register(job, in: store)
    try runner.finish(active, "a", StepAttemptEnd(succeeded: true))
    XCTAssertEqual(try stored([active], in: store), [])
  }

  /// 消し残したフォルダは次の起動で消える。残っている実行と、終わりの記録が無い監視コマンドの確認のフォルダは消えない。
  /// 確認のフォルダには、残ったプロセスを止めるときに使う記録がある。
  func testOnlyFoldersNoLongerInUseAreDeletedOnOpening() throws {
    let store = openStore()
    let job = try Self.define("job")
    try register(job, in: store)
    let kept = try createArtifacts(
      of: saveEndedRun(of: job, in: store, at: Self.base), in: store)
    let check = UUID()
    let checked = try createArtifacts(of: check, in: store)
    try store.save(JobStateChanges(checks: [.launched(check, group: 1)]), now: Self.base)
    let leftover = try createArtifacts(of: UUID(), in: store)
    store.close()

    let reopened = openStore()
    defer { reopened.close() }

    pumpMain(until: { !FileManager.default.fileExists(atPath: leftover.path) }, "消し残しが残っている")
    XCTAssertTrue(FileManager.default.fileExists(atPath: kept.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: checked.path))

    reopened.onRunsRemoved = { XCTFail("確認が終わるたびに、履歴の全体から、使われていない会話を探している") }
    try reopened.save(JobStateChanges(checks: [.ended(check)]), now: Self.base)
    pumpMain(until: { !FileManager.default.fileExists(atPath: checked.path) }, "確認のフォルダが残っている")
  }

  // MARK: - やり直しとログ

  /// やり直しても、前に失敗した理由と出力を後から読める。残すのは、新しい 10 回分。
  func testLogsOfEarlierAttemptsStayReadableUpToTen() throws {
    let store = openStore()
    let job = try Self.define("job")
    try register(job, in: store)
    var runner = StoredJobRunner(store, now: Self.base)
    let run = try runner.start(job)
    for attempt in 1...11 {
      if attempt > 1 { try runner.operate(run) { try $0.rerun() } }
      try runner.finish(
        run, "a",
        StepAttemptEnd(
          succeeded: false, reason: "reason \(attempt)", output: StepOutput("output \(attempt)")))
    }

    let logs = try store.attempts(of: StepAddress(run: run, step: "a"))

    XCTAssertEqual(logs.map(\.number), Array(2...11))
    XCTAssertEqual(logs.first?.end?.reason, "reason 2")
    XCTAssertEqual(logs.first?.end?.output?.text, "output 2")
  }

  /// 後続が参照する値は、最も新しい記録のもの。強制正常でも出力と終了コードを保ち、未着手に戻すと無くなる。
  func testTheResultOfAStepFollowsItsLatestAttempt() throws {
    let store = openStore()
    let job = try Self.define("job")
    try register(job, in: store)
    var runner = StoredJobRunner(store, now: Self.base)
    let run = try runner.start(job)
    func result() throws -> JobValues.StepResult? {
      try XCTUnwrap(store.run(run)).run.get().values.steps["a"]
    }
    try runner.finish(
      run, "a", StepAttemptEnd(succeeded: false, exitCode: 1, output: StepOutput("first")))

    try runner.operate(run) { try $0.forceSucceed("a") }
    XCTAssertEqual(try result(), .init(status: .succeeded, exitCode: 1, output: "first"))

    runner.now = Self.hours(1)
    try runner.operate(run) { try $0.rerun(from: ["a"]) }
    XCTAssertNil(try result())
    XCTAssertNil(try store.run(run)?.endedAt)

    runner.now = Self.hours(2)
    try runner.finish(
      run, "a", StepAttemptEnd(succeeded: true, exitCode: 0, output: StepOutput("second")))
    XCTAssertEqual(try result(), .init(status: .succeeded, exitCode: 0, output: "second"))
    XCTAssertEqual(try store.run(run)?.endedAt, Self.hours(2), "履歴を残す範囲は、終わり直した日時で決まる")
  }

  /// 発言も終了コードも無い失敗でも、使った会話は結果に残る。残らないと、後のステップが同じ会話を続けられない。
  func testTheConversationOfAStepComesBackEvenWithoutOtherResults() throws {
    let store = openStore()
    let job = try Self.define("job")
    try register(job, in: store)
    var runner = StoredJobRunner(store, now: Self.base)
    let run = try runner.start(job)
    let step = StepAddress(run: run, step: "a")
    let conversation = UUID()
    try store.save(
      JobStateChanges(
        attempts: [.assigned(step, conversation: conversation)]
          + [7, 9, 7].map { .launched(step, group: $0) }), now: Self.base)
    XCTAssertEqual(
      try store.openAttempts(),
      [OpenStepAttempt(step: step, conversation: conversation, processGroups: [7, 9])],
      "番号が使い回されても、1 つだけ残る")

    try runner.finish(
      run, "a", StepAttemptEnd(succeeded: false, reason: "stopped"), conversation: conversation)
    store.close()

    XCTAssertEqual(
      try XCTUnwrap(openStore().run(run)).run.get().values.steps["a"],
      .init(status: .failed, conversation: conversation))
  }

  /// 進め直した実行は、受け付けからやり直すので、待っている実行の後ろに並ぶ。
  func testARerunGoesBehindTheRunsAlreadyWaiting() throws {
    let store = openStore()
    let job = try Self.define("job", ["concurrency": ["kind": "queue"]])
    try register(job, in: store)
    var runner = StoredJobRunner(store, now: Self.base)
    let first = try runner.start(job)
    let second = try runner.start(job)
    try runner.finish(first, "a", StepAttemptEnd(succeeded: false))

    try runner.operate(first) { try $0.rerun() }

    XCTAssertEqual(try store.unfinishedRuns().readable.map(\.id), [second, first])
  }

  /// 作業場の片付けが済むまで、その実行も、呼んだ実行も、ジョブを消しても残る。
  func testRunsAreKeptUntilTheirWorktreeIsSettled() throws {
    let store = openStore()
    let job = try Self.define("job")
    try register(job, in: store)
    let caller = try cancelledRun(of: job, stage: .begun)
    var called = JobRun(
      id: UUID(), workspace: Self.workspace, definition: job,
      caller: StepAddress(run: caller.id, step: "a"), inputs: JobValues(triggerKind: .subjob),
      stage: .begun)
    try called.cancel()
    let worktree = JobWorktree(
      state: .ready, repository: "/r", path: "/w", branch: "b", folder: "", commit: "c")
    try store.save(
      JobStateChanges(runs: [caller, called], worktrees: [called.id: worktree]), now: Self.base)
    XCTAssertEqual(try store.unsettledWorktrees(), [called.id: worktree])

    XCTAssertTrue(try store.deleteJob(Self.key("job"), now: Self.base))
    XCTAssertEqual(try stored([caller.id, called.id], in: store), [caller.id, called.id])

    try store.save(
      JobStateChanges(worktrees: [called.id: worktree.with(.kept, reason: "x")]), now: Self.base)
    XCTAssertEqual(try stored([caller.id, called.id], in: store), [])
  }
}
