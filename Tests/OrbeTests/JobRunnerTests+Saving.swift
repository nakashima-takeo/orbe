import Darwin
import OrbeJobCore
import OrbeTestSupport
import SQLite3
import XCTest

@testable import Orbe

/// 保存できない間の扱い。空き容量の不足の代わりに、書き込みを拒否するトリガーを DB に置く。
extension JobRunnerTests {
  /// 動かす操作は、保存できなければ何も変えずに拒否する。
  func testStartingIsRefusedWhenItCannotBeSaved() throws {
    openRunner()
    try register("job", steps: [Self.shell("a", "echo ran >> '\(path("log"))'")])
    try blockSaving()

    XCTAssertThrowsError(try start("job"))

    try unblockSaving()
    XCTAssertEqual(try ended(start("job")).status, .succeeded, "拒否した実行は、次の起動を妨げない")
    XCTAssertEqual(try String(contentsOfFile: path("log"), encoding: .utf8), "ran\n")
  }

  /// 保存できないために拒否したことが、理由から分かる。待つ時間の上限を過ぎた実行が残っていることを理由にすると、直し方が分からない。
  func testAnOperationThatCannotEndAnOverdueRunIsRefusedForTheSavingError() throws {
    var now = Self.at("08:00")
    openRunner { now }
    let gate = try CommandGate()
    try register("blocker", ["resources": ["db"]], steps: [Self.shell("a", gate.wait)])
    try register(
      "job", ["resources": ["db"], "waitTimeoutSeconds": 1800], steps: [Self.shell("a", "true")])
    _ = try start("blocker")
    _ = try start("job")
    try blockSaving()
    now = Self.at("09:00")

    XCTAssertThrowsError(try start("job")) { XCTAssertTrue("\($0)".contains("full"), "\($0)") }
  }

  /// 中断は、空き容量を使い切っているジョブを止められるように、保存できなくても効く。終わったコマンドの結果は、保存できるまで保ち、
  /// それまで次へ進まない。
  func testWhileSavingFailsCancellingWorksAndResultsAreKept() throws {
    openRunner(isTimed: true)
    let gate = try CommandGate()
    let hang = try CommandGate("hang")
    try register(
      "job",
      steps: [
        Self.shell("a", "touch '\(path("a"))'; \(gate.wait); echo out"),
        Self.shell(
          "b", "touch '\(path("b"))'; echo \"$A\"",
          ["dependsOn": ["a"], "env": ["A": "{{steps.a.output}}"]]),
      ])
    try register("hog", steps: [Self.shell("a", "\(record("$$", in: "pid")); \(hang.wait)")])
    let (job, hog) = (try start("job"), try start("hog"))
    for name in ["a", "pid"] { awaitFile(name) }
    try blockSaving()

    try runner.cancel(hog)
    assertGone(try pid(in: "pid"))
    try gate.open()
    pumpMain(until: { runner.commands.isEmpty }, "前提: コマンドの終わりが届いている")
    clock.advance(by: JobRunner.saveRetryInterval)

    XCTAssertFalse(exists("b"))
    XCTAssertEqual(try stored(job).statuses, ["a": .running, "b": .planned])

    try unblockSaving()
    clock.advance(by: JobRunner.saveRetryInterval)

    let run = try ended(job)
    XCTAssertEqual(run.status, .succeeded)
    XCTAssertEqual(run.result("b")?.output, "out")
    XCTAssertEqual(try stored(hog).status, .cancelled)
  }

  /// 1 つの実行の中断と違い、まだ何も動かしていないので、保存できなければ拒否する。
  func testCancellingTheWaitingRunsIsRefusedWhenItCannotBeSaved() throws {
    openRunner()
    let gate = try CommandGate()
    try register(
      "job", ["concurrency": ["kind": "queue"]], steps: [Self.shell("a", gate.wait)])
    _ = try start("job")
    let waiting = try start("job")
    try blockSaving()

    XCTAssertThrowsError(try runner.cancelWaitingRuns(of: JobStoreTests.key("job")))

    XCTAssertEqual(try stored(waiting).status, .queued)
    XCTAssertEqual(runner.runs[waiting]?.status, .queued)
  }

  /// プロセスの番号の記録が無いコマンドか AI が動くと、Orbe が強制終了した後に、残ったプロセスを見つけられない。会話の ID の記録が
  /// 無い AI が動くと、どの実行のものか分からない会話が残る。
  func testAStepThatCannotBeRecordedNeverRuns() throws {
    try HarnessEngineTestSupport.stageBundledOrbeMcp()
    openRunner()
    try register(
      "command", steps: [Self.shell("a", "touch '\(path("ran"))'", ["retry": ["count": 3]])])
    try register("agent", steps: [Self.agent("a", "!say x")])

    for (writing, job, trace) in [
      ("INSERT ON step_processes", "command", "ran"),
      ("INSERT ON step_processes", "agent", "agent-env.json"),
      ("UPDATE OF conversation_id ON step_attempts", "agent", "agent-env.json"),
    ] {
      try execute(
        "CREATE TRIGGER full BEFORE \(writing) BEGIN SELECT RAISE(ABORT, 'full'); END")
      XCTAssertEqual(try ended(start(job)).status, .failed, "\(job): \(writing)")
      XCTAssertFalse(exists(trace), "\(job): \(writing)")
      try execute("DROP TRIGGER full")
    }
  }

  /// 空き容量の不足のように、利用者が直せる原因を、理由から読み取れるようにする。
  func testAStepWhoseFolderCannotBeCreatedSaysWhy() throws {
    openRunner()
    try blockRunFolders()
    try register("command", steps: [Self.shell("a", "true")])
    try register("agent", steps: [Self.agent("a", "!say x")])

    for job in ["command", "agent"] {
      XCTAssertEqual(
        try ended(start(job)).steps["a"]?.reason,
        "could not create the artifacts folder: Not a directory", job)
    }
  }

  /// 消してから中断すると、間で強制終了したときに、消したジョブの待っていた実行が、次の起動で動く。
  func testARunIsCancelledBeforeItsJobIsDeleted() throws {
    openRunner()
    try register(
      "job", steps: [Self.shell("a", "true"), Self.shell("b", "true", ["dependsOn": ["a"]])])
    let id = try start("job")
    try runner.hold(StepAddress(run: id, step: "b"))
    pumpMain(until: { (try? stored(id).status) == .held }, "前提: 保留で待っている")
    try execute(
      "CREATE TRIGGER full BEFORE DELETE ON jobs BEGIN SELECT RAISE(ABORT, 'full'); END")

    XCTAssertThrowsError(try runner.delete(JobKey(workspace: Self.workspace, id: "job")))

    XCTAssertEqual(try stored(id).status, .cancelled)
  }

  /// 中断を保存できないまま消すと、消したジョブの待っていた実行が、次の起動で動く。
  func testAJobIsNotDeletedWhenCancellingItsRunsCannotBeSaved() throws {
    openRunner()
    try register(
      "job", steps: [Self.shell("a", "true"), Self.shell("b", "true", ["dependsOn": ["a"]])])
    let id = try start("job")
    try runner.hold(StepAddress(run: id, step: "b"))
    pumpMain(until: { (try? stored(id).status) == .held }, "前提: 保留で待っている")
    let key = JobKey(workspace: Self.workspace, id: "job")
    // ジョブの削除も `runs` を書き換えるので、中断の保存だけを拒否する。
    try execute(
      "CREATE TRIGGER full BEFORE UPDATE OF status ON runs BEGIN SELECT RAISE(ABORT, 'full'); END")

    XCTAssertThrowsError(try runner.delete(key))

    XCTAssertNotNil(try runner.store.job(key))
    try execute("DROP TRIGGER full")
    XCTAssertTrue(try runner.delete(key))
    XCTAssertNil(try runner.store.run(id))
  }

  /// 記録できないまま動かすと、次の起動で DB が退避され、残ったプロセスを見つけられない。
  func testEveryRunIsStoppedWhenTheDatabaseBreaks() throws {
    openRunner()
    let gate = try CommandGate()
    try register("job", steps: [Self.shell("a", "\(record("$$", in: "pid")); \(gate.wait)")])
    // SQLite の既定のキャッシュの大きさ（2 MB）を超えて書き、壊した所をファイルから読ませる。
    let large = (0..<20).map { "large\($0)" }
    // `register` は、そのたびにすべての定義を読み直すので、大きい定義を並べると時間がかかる。
    for id in large {
      let script = "true # " + String(repeating: "x", count: 200_000)
      let definition = try JobStoreTests.define(id, steps: [Self.shell("a", script)])
      _ = try runner.store.setJob(definition, in: Self.workspace, basedOn: nil, now: Date())
    }
    runner.close()
    openRunner()
    _ = try start("job")
    awaitFile("pid")
    let handle = try FileHandle(
      forWritingTo: jobsFolder().appendingPathComponent("db.sqlite"))
    let size = try handle.seekToEnd()
    try handle.seek(toOffset: 8192)
    try handle.write(contentsOf: Data(repeating: 0x5A, count: Int(size) - 8192))
    try handle.close()

    XCTAssertThrowsError(try large.forEach { _ = try start($0) })

    assertGone(try pid(in: "pid"))
    XCTAssertThrowsError(try start("job"))
  }

  /// 監視コマンドも、記録できないまま動かすと、次の起動で、残ったプロセスを見つけられない。
  func testTheWatchCommandIsStoppedWhenTheDatabaseBreaks() throws {
    openRunner()
    let gate = try CommandGate()
    try register(
      "job", ["triggers": [watch(["shell": "\(record("$$", in: "pid")); \(gate.wait)"])]],
      steps: [Self.shell("a", "true")])
    awaitFile("pid")

    XCTAssertThrowsError(
      try runner.store.perform { _ in throw SQLiteError(code: SQLITE_CORRUPT, message: "broken") })

    assertGone(try pid(in: "pid"))
  }

  /// 操作できるようになる前に DB が壊れたときも、待っている操作に知らせる。知らせないと、制御 API の返事も、画面からのワークスペースの削除も、止まったままになる。
  func testWaitingOperationsAreAnsweredWhenTheDatabaseBreaksDuringRecovery() {
    launchRunner { Date() }
    var isAnswered = false
    runner.whenReady { isAnswered = true }
    runner.store.whenSettled { [runner] in
      try? runner.store.perform { _ in throw SQLiteError(code: SQLITE_CORRUPT, message: "") }
    }

    pumpMain(until: { isAnswered }, "待っている操作に知らせない")

    XCTAssertFalse(runner.store.isAvailable, "前提: 壊れたとみなしている")
  }
}
