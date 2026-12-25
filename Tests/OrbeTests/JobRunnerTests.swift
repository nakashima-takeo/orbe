import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 登録したジョブのコマンドが本当に動き、結果が後のステップへ渡り、決めたとおりに止まること。製品の `JobRunner`・ジョブ DB・シェルで
/// 動かし、保存された実行と、コマンドが残したものを見る。
///
/// 壊れると何が起きるか: 失敗したコマンドが成功と記録される。止めたはずのコマンドが、画面のどこにも出ないまま動き続ける。同時に動いては
/// いけないジョブが同時に動く。アプリの終了や強制終了の後に、待っていたジョブが失われるか、リソースを塞いだまま二度と動かなくなる。
/// 無関係なプロセスを止める。
@MainActor
final class JobRunnerTests: OrbeTestCase {
  nonisolated static let workspace = JobStoreTests.workspace

  let clock = ManualClock()
  lazy var timers = clock.makeTimers()
  /// ワークスペースのフォルダ。
  lazy var folders = [Self.workspace: TestScratch.caseDir.path]
  /// 開いているタブと、未保存の文書。
  var windowUsage = WorktreeUsage()
  /// Mac のタイムゾーン。
  var localTimeZone = TimeZone.gmt
  lazy var harness = Self.fakeHarness()
  /// macOS が Orbe の動きを抑えるのを、止めている間だけある。
  weak var activity: NSObject?
  /// 開いた順。閉じたものも含む。
  var runners: [JobRunner] = []
  var runner: JobRunner { runners[runners.count - 1] }

  /// テストの成否によらず、起動したコマンドと会話を残さない。
  override func tearDown() {
    for runner in runners { runner.closeAndStop() }
    pumpMain(
      until: {
        clock.advance(by: JobCommand.grace.kill)
        return runners.allSatisfy(\.isIdle)
      }, timeout: 20, "コマンドか会話が残っている")
    harness.finalizeForTermination()
    super.tearDown()
  }

  // MARK: - 結果の受け渡し

  func testResultsAndArtifactsReachLaterStepsAndCalledJobs() throws {
    openRunner()
    try register(
      "child", ["params": ["value": JobFields(), "file": JobFields()]],
      steps: [
        Self.shell(
          "c", #"echo "$VALUE|$(cat "$FILE")""#,
          ["env": ["VALUE": "{{params.value}}", "FILE": "{{params.file}}"]])
      ])
    try register(
      "parent",
      steps: [
        Self.shell(
          "a",
          #"echo hello; echo '{"n":[1,2]}' > "$ORBE_JOB_OUTPUT"; echo art > "$ORBE_JOB_ARTIFACTS/x""#
        ),
        Self.shell(
          "b", #"echo "$TEXT|$ITEM|$(cat "$ORBE_JOB_ARTIFACTS/x")""#,
          [
            "dependsOn": ["a"],
            "env": ["TEXT": "{{steps.a.output}}", "ITEM": "{{steps.a.json.n[1]}}"],
          ]),
        Self.subjob(
          "s", "child",
          [
            "dependsOn": ["b"],
            "params": ["value": "{{steps.a.json.n}}", "file": "{{run.artifacts}}/x"],
          ]),
      ])

    let run = try ended(start("parent"))

    XCTAssertEqual(run.status, .succeeded)
    XCTAssertEqual(run.result("b")?.output, "hello|2|art")
    let called = try stored(XCTUnwrap(run.steps["s"]?.calledRun))
    XCTAssertEqual(called.result("c")?.output, "[1,2]|art")
  }

  /// 実行の場所は、最初のステップが始まるときに決まる。場所を書かないジョブは、呼ばれると、呼んだ側の場所で動く。
  func testACalledJobRunsWhereItsCallerRunsUnlessItNamesAPlace() throws {
    openRunner()
    let gate = try CommandGate()
    for (id, fields) in [("follows", [:]), ("named", ["location": ["kind": "workspace"]])] {
      try register(id, fields, steps: [Self.shell("a", "pwd -P")])
    }
    try register(
      "parent",
      steps: [Self.shell("a", gate.wait)]
        + ["follows", "named"].map { Self.subjob($0, $0, ["dependsOn": ["a"]]) })
    let (first, second) = (try makeFolder("first"), try makeFolder("second"))
    folders[Self.workspace] = first
    let id = try start("parent")
    folders[Self.workspace] = second
    try gate.open()

    let run = try ended(id)

    XCTAssertEqual(run.directory, first)
    for (step, folder) in [("follows", first), ("named", second)] {
      let called = try stored(XCTUnwrap(run.steps[step]?.calledRun))
      XCTAssertEqual(called.directory, folder, step)
      XCTAssertEqual(called.result("a")?.output, folder, step)
    }
  }

  private func makeFolder(_ name: String) throws -> String {
    try FileManager.default.createDirectory(atPath: path(name), withIntermediateDirectories: true)
    return try XCTUnwrap(realpath(path(name), nil).map { String(cString: $0) })
  }

  // MARK: - 同時に動かさない

  /// リソースは、登録した容量まで同時に使える。中断した実行の分は、プロセスが止まるまで空かない。
  func testAResourceIsFreedOnlyAfterTheCancelledProcessEnds() throws {
    openRunner()
    let gate = try CommandGate()
    _ = try runner.store.setResource("db", capacity: 2, basedOn: nil)
    for id in ["x", "y", "z"] {
      try register(
        id, ["resources": ["db"]], steps: [Self.shell("a", "touch '\(path(id))'; \(gate.wait)")])
    }
    let (x, y, z) = (try start("x"), try start("y"), try start("z"))
    XCTAssertEqual(try [x, y, z].map { try stored($0).status }, [.running, .running, .queued])
    awaitFile("x")

    try runner.cancel(x)

    XCTAssertEqual(try stored(z).status, .queued, "中断を求めただけでは空かない")
    XCTAssertEqual(try ended(x).status, .cancelled)
    XCTAssertEqual(try stored(z).status, .running)
    try gate.open()
    XCTAssertEqual(try [y, z].map { try ended($0).status }, [.succeeded, .succeeded])
  }

  /// 順番待ちとリソースの空き待ちは、ほかに何も起きなくても、上限の時間で失敗になる。
  func testWaitingPastTheLimitFailsWithoutAnyOtherEvent() throws {
    openRunner()
    let gate = try CommandGate()
    let limit: JobFields = ["waitTimeoutSeconds": 1]
    try register(
      "turn", limit.merging(["concurrency": ["kind": "queue"]]) { $1 },
      steps: [Self.shell("a", gate.wait, ["resources": ["db"]])])
    try register("slot", limit, steps: [Self.shell("a", "true", ["resources": ["db"]])])
    let holder = try start("turn")
    let waiting = [try start("turn"), try start("slot")]

    for run in try waiting.map({ try ended($0) }) { XCTAssertEqual(run.status, .failed) }

    XCTAssertEqual(try waiting.flatMap { try attempts($0) }, [], "コマンドは動いていない")
    XCTAssertEqual(try stored(holder).status, .running)
  }

  // MARK: - やり直し

  /// 成功したステップは、呼んだ実行の中のものも含めて動かし直さず、その出力と成果物を使う。
  func testARerunContinuesFromTheFailedStep() throws {
    openRunner()
    let log = path("log")
    try register(
      "child",
      steps: [
        Self.shell("c1", "echo c1 >> '\(log)'; echo one"),
        Self.shell(
          "c2", "echo c2 >> '\(log)'; [ -e '\(path("fixed"))' ] && echo \"$ONE\"",
          ["dependsOn": ["c1"], "env": ["ONE": "{{steps.c1.output}}"]]),
      ])
    try register(
      "parent",
      steps: [
        Self.shell("a", "echo a >> '\(log)'; echo out; echo art > \"$ORBE_JOB_ARTIFACTS/x\""),
        Self.subjob("s", "child", ["dependsOn": ["a"]]),
        Self.shell(
          "z", #"echo "$OUT|$(cat "$ORBE_JOB_ARTIFACTS/x")""#,
          ["dependsOn": ["s"], "env": ["OUT": "{{steps.a.output}}"]]),
      ])
    let id = try start("parent")
    XCTAssertEqual(try ended(id).status, .failed)
    FileManager.default.createFile(atPath: path("fixed"), contents: nil)

    XCTAssertEqual(try runner.rerun(id), ["s", "z"])

    let run = try ended(id)
    XCTAssertEqual(run.status, .succeeded)
    XCTAssertEqual(run.result("z")?.output, "out|art")
    let called = try stored(XCTUnwrap(run.steps["s"]?.calledRun))
    XCTAssertEqual(called.result("c2")?.output, "one")
    XCTAssertEqual(try String(contentsOfFile: log, encoding: .utf8), "a\nc1\nc2\nc2\n")
  }

  /// 終わった実行にも使える。続きがあれば動かし、無ければ、結果だけを改める。
  func testForcingAFailedStepToSucceedContinuesOrSettlesTheEndedRun() throws {
    openRunner()
    try register(
      "job",
      steps: [Self.shell("a", "exit 1"), Self.shell("b", "exit 1", ["dependsOn": ["a"]])])
    let id = try start("job")
    XCTAssertEqual(try ended(id).status, .failed)

    _ = try runner.forceSucceed(StepAddress(run: id, step: "a"))

    XCTAssertEqual(try ended(id).statuses, ["a": .succeeded, "b": .failed])
    XCTAssertEqual(try attempts(id, "b").count, 1)

    _ = try runner.forceSucceed(StepAddress(run: id, step: "b"))

    XCTAssertEqual(try stored(id).status, .succeeded)
    XCTAssertEqual(try attempts(id, "b").count, 1, "動かし直さない")
  }

  // MARK: - 削除

  /// 削除した workspace の実行を止め、ジョブと履歴を消す。ほかの workspace の、同じ ID のジョブには触らない。
  func testRemovingAWorkspaceStopsItsRunsAndDeletesItsJobs() throws {
    openRunner()
    let gate = try CommandGate()
    let kept = UUID()
    folders[kept] = folders[Self.workspace]
    for (workspace, name) in [(Self.workspace, "removed"), (kept, "kept")] {
      try register(
        "job", steps: [Self.shell("a", "\(record("$$", in: name)); \(gate.wait)")], in: workspace)
    }
    let removed = try start("job")
    let other = try runner.start(JobKey(workspace: kept, id: "job"))
    for name in ["removed", "kept"] { awaitFile(name) }
    folders[Self.workspace] = nil

    runner.removeWorkspace(Self.workspace)

    assertGone(try pid(in: "removed"))
    assertRemoved(removed)
    XCTAssertEqual(try runner.store.jobs().map(\.key.workspace), [kept])
    XCTAssertEqual(try stored(other).status, .running)
    try gate.open()
    XCTAssertEqual(try ended(other).status, .succeeded)
  }

  /// ほかのジョブから呼ばれた実行は、呼んだ側の一部なので続ける。
  func testDeletingAJobStopsOnlyTheRunsStartedOnTheirOwn() throws {
    openRunner()
    let gate = try CommandGate()
    try register("job", steps: [Self.shell("a", "\(record("$$", in: "pid")); \(gate.wait)")])
    let alone = try start("job")
    awaitFile("pid")
    try register("job", steps: [Self.shell("a", gate.wait)])
    try register("caller", steps: [Self.subjob("s", "job")])
    let caller = try start("caller")
    let called = try XCTUnwrap(stored(caller).steps["s"]?.calledRun)
    try register("caller", steps: [Self.shell("a", "true")])

    XCTAssertTrue(try runner.delete(JobKey(workspace: Self.workspace, id: "job")))

    assertGone(try pid(in: "pid"))
    assertRemoved(alone)
    XCTAssertEqual(try stored(called).status, .running)
    try gate.open()
    XCTAssertEqual(try ended(caller).status, .succeeded)
  }

  // MARK: - 多くのコマンド

  /// 終わりを待つコマンドの数だけスレッドを塞ぐと、GCD のスレッドが尽きて、アプリのほかの裏の処理が始まらなくなる。
  func testManyRunningCommandsDoNotBlockOtherBackgroundWork() throws {
    openRunner()
    let gate = try CommandGate()
    let count = 80
    try register(
      "many",
      steps: (0..<count).map {
        ["id": "s\($0)", "kind": "command", "command": "cat", "args": [gate.path]]
      })
    let run = try start("many")
    pumpMain(
      until: {
        (try? runner.store.openAttempts().count { !$0.processGroups.isEmpty }) == count
      }, timeout: 30, "前提: すべてのコマンドが動いている")

    let done = DispatchSemaphore(value: 0)
    for qos in [DispatchQoS.QoSClass.userInitiated, .default, .utility] {
      DispatchQueue.global(qos: qos).async { done.signal() }
      XCTAssertEqual(done.wait(timeout: .now() + 10), .success, "\(qos)")
    }

    try runner.cancel(run)
    XCTAssertEqual(try ended(run).status, .cancelled)
  }
}
