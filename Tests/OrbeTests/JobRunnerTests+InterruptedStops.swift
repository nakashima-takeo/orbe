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

  /// エージェントの CLI は、Orbe との接続が切れると、起動したものを残して終わる。子エージェントの CLI が残したものも止める。
  func testProcessesLeftByAgentsAfterACrashAreStoppedBeforeTheNextRunStarts() throws {
    try HarnessEngineTestSupport.stageBundledOrbeMcp()
    let cli = path("cli.sh")
    try """
    #!/bin/sh
    (trap '' TERM; exec /bin/sleep 120) &
    echo $! > "\(path("left"))-$$.tmp"; mv "\(path("left"))-$$.tmp" "\(path("left"))-$$"
    exec '\(HarnessTestSupport.fakeACPPath)' "$@"
    """.write(toFile: cli, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli)
    harness.effectiveSettingsForWorkspace = { _ in
      var layer = SettingsLayer()
      layer[SettingKeys.harnessAdapterCommand(for: .claude)] = "'\(cli)' --cli-style claude"
      return EffectiveSettings(layer)
    }
    openRunner()
    try register(
      "holder", Self.port,
      steps: [Self.agent("a", #"!tool Agent {"prompt":"!hang"}"#, ["cli": "claude"])])
    try register("next", Self.port, steps: [Self.shell("a", "true")])
    let holder = try start("holder")
    var leaders: [pid_t] = []
    var connections: [HarnessACPConnection] = []
    pumpMain(
      until: {
        leaders = (try? runner.store.openAttempts().first?.processGroups) ?? []
        connections = harness.hubRegistry.activeHubs.flatMap(\.sessionList)
          .compactMap(\.connection)
        return leaders.count == 2 && Set(connections.map(\.process.pid)) == Set(leaders)
          && leaders.allSatisfy { exists("left-\($0)") }
      }, timeout: 20, "前提: 親と子の CLI につながっている")
    let left = try leaders.map { try pid(in: "left-\($0)") }
    defer { for pid in left { kill(pid, SIGKILL) } }
    let next = try start("next")
    let records = try leaders.map { try groupRecord($0, of: holder) }
    let started = mach_absolute_time()
    pumpMain(
      until: { records.allSatisfy { $0.time.map { $0 > started } == true } },
      "動いている間に更新していない")

    // 強制終了した Orbe は、CLI の終わりに気づいて片付けることも、記録を更新することも無い。
    for connection in connections { connection.ioQueue.suspend() }
    defer { for connection in connections { connection.ioQueue.resume() } }
    try crash()
    for leader in leaders {
      kill(leader, SIGKILL)
      pumpMain(until: { reapIfExited(leader) }, "前提: CLI が終わる")
    }
    XCTAssertEqual(left.map { kill($0, 0) }, [0, 0], "前提: CLI の起動したものが残っている")

    try reopenStoppingLeftovers()

    for pid in left { assertGone(pid) }
    XCTAssertEqual(try ended(next).status, .succeeded)
    let reason = try XCTUnwrap(stored(holder).steps["a"]?.reason)
    for leader in leaders { XCTAssertFalse(reason.contains("\(leader)"), reason) }
  }

  /// 空き容量が無いと、読めない実行を中断にしたことも保存できない。保存する前に Orbe が終わっても、次の起動で中断にし直す。
  func testRunsThatCannotContinueAreCancelledOnceTheDiskHasSpace() throws {
    for quits in [false, true] {
      openRunner(isTimed: true)
      let name = "\(quits)"
      try register(
        "holder", Self.port, steps: [Self.shell("a", "\(stubbornSleep(pidIn: name)); wait")])
      try register("next", Self.port, steps: [checkingStep(pidIn: name)])
      try register("callee", Self.port, steps: [Self.shell("a", "touch '\(path("called"))'")])
      try register("caller", steps: [Self.subjob("call", "callee")])
      let holder = try start("holder")
      for file in [name, name + ".ready"] { awaitFile(file) }
      let caller = try start("caller")
      let callee = try XCTUnwrap(runner.runs.runs.first { $0.caller?.run == caller }).id
      let next = try start("next")
      let left = try pid(in: name)
      defer { kill(left, SIGKILL) }
      try execute(
        "UPDATE runs SET definition_json = '{}' WHERE job_id IN ('holder', 'caller')")
      try crash()

      var restarted = ManualClock()
      var returned: JobRunStatus?
      try withFullDisk(in: jobsFolder()) {
        restarted = try reopenStoppingLeftovers()

        assertGone(left)
        XCTAssertEqual(runner.phase, .ready, name)
        XCTAssertNil(try XCTUnwrap(runner.store.run(holder)).endedAt, "前提: 保存できていない")
        XCTAssertThrowsError(try start("next"), name)
        try runner.wait(for: holder, seconds: 3600) { _ in
          returned = try? self.runner.store.run(holder)?.status
        }
        XCTAssertNil(returned, "\(name): 保存する前の内容を、終わったものとして返している")
        if quits { try crash() }
      }
      if quits { openRunner() } else { restarted.advance(by: JobRunner.saveRetryInterval) }

      XCTAssertEqual(try ended(next).result("a")?.output, "alone", name)
      for run in [holder, caller, callee] {
        let run = try XCTUnwrap(runner.store.run(run), name)
        XCTAssertEqual(run.status, .cancelled, name)
        XCTAssertNotNil(run.reason, name)
      }
      XCTAssertFalse(exists("called"), "\(name): 読めない実行から呼ばれた実行を続けている")
      if !quits { XCTAssertEqual(returned, .cancelled) }
      runner.close()
    }
  }

  /// 読めない実行と、そこから呼ばれた実行の作業場は、中断にしたことを保存できてから片付ける。
  func testWorktreesOfRunsThatCannotContinueAreCleanedUpOnceTheRunsAreSaved() throws {
    let repo = try TempGitRepo()
    folders[Self.workspace] = repo.root
    openRunner(isTimed: true)
    let gate = try CommandGate()
    for job in ["ready", "creating", "callee"] {
      try register(job, Self.location("removeAlways"), steps: [Self.shell("a", gate.wait)])
    }
    try register("caller", steps: [Self.subjob("call", "callee")])
    let (ready, creating, caller) = (try start("ready"), try start("creating"), try start("caller"))
    let callee = try XCTUnwrap(runner.runs.runs.first { $0.caller?.run == caller }).id
    let owners: Set = [ready, creating, callee]
    pumpMain(
      until: { runner.worktrees.count == 3 && runner.creations.isEmpty }, timeout: 20, "作業場ができない")
    let made = try worktree(of: creating)
    try execute(
      """
      UPDATE runs SET definition_json = '{}' WHERE job_id IN ('ready', 'creating', 'caller');
      UPDATE runs SET worktree_state = 'creating', directory = NULL WHERE job_id = 'creating'
      """)
    try crash()

    var restarted = ManualClock()
    try withFullDisk(in: jobsFolder()) {
      restarted = try reopenStoppingLeftovers()

      XCTAssertNil(try XCTUnwrap(runner.store.run(callee)).endedAt, "前提: 保存できていない")
      XCTAssertEqual(runner.reclaimingRepositories, [], "中断にしたことを保存する前に、片付けている")
      XCTAssertEqual(Set(runner.worktrees.keys), owners)
    }
    restarted.advance(by: JobRunner.saveRetryInterval)

    pumpMain(
      until: { (try? runner.store.unsettledWorktrees().isEmpty) == true }, timeout: 20,
      "作業場の片付けが済まない")
    for run in owners { XCTAssertEqual(try runner.store.run(run)?.status, .cancelled) }
    let kept = try worktree(of: ready)
    XCTAssertEqual(kept.state, .kept)
    XCTAssertEqual(kept.reason, "the job definition cannot be read")
    XCTAssertEqual(GitWorktreeCondition(ofWorktreeAt: kept.path), .intact)
    assertRemoved(try worktree(of: callee), from: repo)
    XCTAssertNil(try runner.store.worktree(of: creating))
    XCTAssertFalse(FileManager.default.fileExists(atPath: made.path))
  }

  /// 止めた後の記録を保存できない。中断にするのは、空き容量ができて、保存できてから。
  func testLeftoverProcessesAreStoppedOnAFullDisk() throws {
    openRunner(isTimed: true)
    try register(
      "holder", Self.port, steps: [Self.shell("a", "\(stubbornSleep(pidIn: "pid")); wait")])
    try register("next", Self.port, steps: [checkingStep(pidIn: "pid")])
    let holder = try start("holder")
    for name in ["pid", "pid.ready"] { awaitFile(name) }
    let next = try start("next")
    let left = try pid(in: "pid")
    defer { kill(left, SIGKILL) }
    try crash()

    var restarted = ManualClock()
    try withFullDisk(in: jobsFolder()) {
      restarted = try reopenStoppingLeftovers()

      assertGone(left)
      XCTAssertEqual(try stored(holder).status, .running, "前提: 保存できていない")
    }
    restarted.advance(by: JobRunner.saveRetryInterval)

    XCTAssertEqual(try ended(next).result("a")?.output, "alone")
    XCTAssertEqual(try stored(holder).status, .cancelled)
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
