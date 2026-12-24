import Darwin
import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// コマンドが動いている間や、止めている途中で Orbe が強制終了しても、次の起動で、残ったプロセスを止めてから次へ進むこと。
extension JobRunnerTests {
  /// 起動したシェルが先に終わり、環境変数を読めない macOS 付属のプログラムだけが残る。Orbe が止める経路ごとに確かめる。
  func testProcessesLeftByAnInterruptedStopAreStoppedBeforeTheNextRunStarts() throws {
    try leaveAProcess("cancel") { try runner.cancel($0) }
    try leaveAProcess("timeout", ["timeoutSeconds": 60]) { _ in try pass(60, "時間の上限") }
    try leaveAProcess("idle", ["idleTimeoutSeconds": 10]) { _ in try pass(10, "無出力の上限") }
    try leaveAProcess("exit") { holder in
      let record = try groupRecord(try runningGroup(), of: holder)
      let exiting = mach_absolute_time()
      endShell("exit")
      // シェルの終了は、テストと `BackgroundProcess` に別々に届く。記録が更新されてから、強制終了する。
      pumpMain(until: { record.time.map { $0 > exiting } == true }, "シェルが終わった後に更新していない")
    }
    try leaveAProcess("quit") { _ in _ = runner.beginShutdown() }
  }

  /// 強制終了の後に、起動したシェルが自分で終わる。止める処理は一度も動かないので、動いている間の更新だけで証明する。
  func testProcessesLeftByACommandThatEndedAfterACrashAreStoppedBeforeTheNextRunStarts() throws {
    try leaveAProcess("crash", endsAfterCrash: true) { _ in clock.advance(by: 1) }
  }

  /// 監視コマンドの記録がきっかけと一緒に消えると、止め始めてから強制終了したときに、残ったプロセスを見つけられない。
  func testAWatchCommandLeftAfterItsTriggerIsGoneIsStoppedAtTheNextStart() throws {
    let steps = [Self.shell("a", "true")]
    let changes: [(String, (JobKey) throws -> Void)] = [
      ("deleted", { [self] in XCTAssertTrue(try runner.delete($0)) }),
      ("untriggered", { [self] in try register($0.id, steps: steps, in: $0.workspace) }),
      (
        "retyped",
        { [self] in
          try register(
            $0.id, ["triggers": [Self.event(["id": "w"])]], steps: steps, in: $0.workspace)
        }
      ),
      (
        "removed",
        { [self] in
          folders[$0.workspace] = nil
          runner.removeWorkspace($0.workspace)
        }
      ),
    ]
    for (name, change) in changes {
      let left = try leaveAWatchCommand(name, change)
      defer { kill(left, SIGKILL) }
      try reopenStoppingLeftovers()
      assertGone(left)
      XCTAssertEqual(try runner.store.openChecks(), [], name)
      runner.close()
    }
  }

  /// 空き容量が無いまま起動しても、ジョブを使える。残った監視コマンドを止めた記録は、書けるようになってから保存する。
  func testALeftoverCommandWhoseEndCannotBeSavedDoesNotDisableJobs() throws {
    let left = try leaveAWatchCommand("left") { XCTAssertTrue(try runner.delete($0)) }
    defer { kill(left, SIGKILL) }
    try reopenStoppingLeftovers {
      try execute(
        "CREATE TRIGGER full BEFORE DELETE ON open_checks BEGIN SELECT RAISE(ABORT, 'full'); END")
    }
    assertGone(left)
    XCTAssertEqual(try runner.store.openChecks().count, 1, "前提: 記録を消せていない")

    try execute("DROP TRIGGER full")
    try register("job", steps: [Self.shell("a", "true")])
    XCTAssertEqual(try ended(start("job")).status, .succeeded)
    XCTAssertEqual(try runner.store.openChecks(), [])
  }

  /// 空き容量が無く、残す範囲を外れた履歴を消せないまま起動しても、ジョブを使える。
  func testOldRunsThatCannotBeDeletedDoNotDisableJobs() throws {
    var old: UUID?
    let left = try leaveAWatchCommand("left") {
      XCTAssertTrue(try runner.delete($0))
      try register("job", steps: [Self.shell("a", "true")])
      old = try start("job")
      _ = try ended(XCTUnwrap(old))
    }
    defer { kill(left, SIGKILL) }
    let expired = try XCTUnwrap(old)
    try reopenStoppingLeftovers {
      // ジョブを削除した後の、終わった実行と同じ形にする。
      try execute(
        """
        UPDATE runs SET job_number = NULL;
        CREATE TRIGGER full BEFORE DELETE ON runs BEGIN SELECT RAISE(ABORT, 'full'); END
        """)
    }
    XCTAssertNotNil(try runner.store.run(expired), "前提: 履歴を消せていない")

    let run = try start("job")
    try execute("DROP TRIGGER full")
    XCTAssertEqual(try ended(run).status, .succeeded)
    XCTAssertNil(try runner.store.run(expired))
  }

  /// 監視コマンドが動いている間に `change` を行い、起動したシェルだけが終わった所で強制終了する。戻り値は、残った子。
  private func leaveAWatchCommand(
    _ name: String, _ change: (JobKey) throws -> Void
  ) throws -> pid_t {
    openRunner(isTimed: true)
    let job = JobKey(workspace: UUID(), id: "job")
    folders[job.workspace] = path("")
    let script = "\(stubbornSleep(pidIn: name)); wait"
    try register(
      job.id, ["triggers": [watch(["shell": script])]], steps: [Self.shell("a", "true")],
      in: job.workspace)
    for file in [name, name + ".ready"] { awaitFile(file) }
    let leader = try XCTUnwrap(runner.store.openChecks().first?.processGroup)
    let left = try pid(in: name)

    try change(job)

    pumpMain(until: { reapIfExited(leader) }, "\(name): シェルが終わらない")
    try crash()
    XCTAssertEqual(kill(left, 0), 0, "\(name): 前提: 子が残っている")
    return left
  }

  /// `leaveAProcess` のシェルが自分で終わるようにする。
  private func endShell(_ name: String) {
    FileManager.default.createFile(atPath: path(name + ".go"), contents: nil)
  }

  /// `act` の後、シェルが終わるのを待ってから強制終了する。`endsAfterCrash` なら、強制終了してから、シェルを終わらせる。
  private func leaveAProcess(
    _ name: String, _ fields: JobFields = [:], endsAfterCrash: Bool = false,
    _ act: (UUID) throws -> Void
  ) throws {
    openRunner(isTimed: true)
    let script =
      "\(stubbornSleep(pidIn: name)); "
      + "until [ -e '\(path(name + ".go"))' ]; do /bin/sleep 0.05; done"
    try register("holder", Self.port, steps: [Self.shell("a", script, fields)])
    try register("next", Self.port, steps: [checkingStep(pidIn: name)])
    let holder = try start("holder")
    for file in [name, name + ".ready"] { awaitFile(file) }
    let next = try start("next")
    let (leader, left) = (try runningGroup(), try pid(in: name))
    defer { kill(left, SIGKILL) }

    try act(holder)

    if endsAfterCrash {
      try crash()
      endShell(name)
    }
    pumpMain(until: { reapIfExited(leader) }, "\(name): シェルが終わらない")
    if !endsAfterCrash { try crash() }
    XCTAssertEqual(kill(left, 0), 0, "\(name): 前提: 子が残っている")

    try reopenStoppingLeftovers()

    XCTAssertEqual(try ended(next).result("a")?.output, "alone", name)
    XCTAssertEqual(try stored(holder).status, .cancelled, name)
    runner.close()
  }
}
