import Darwin
import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// アプリの終了と強制終了をまたいだ実行。強制終了の代わりに、SIGTERM を受けても終わらないプロセスを残したまま閉じ、同じ DB を開き直す。
extension JobRunnerTests {
  private static let port: JobFields = ["resources": ["port"]]

  /// 今動いているコマンドの、プロセスグループの番号。
  private func runningGroup() throws -> pid_t {
    try XCTUnwrap(runner.store.openAttempts().first?.processGroups.first).number
  }

  /// SIGTERM を無視する子（環境変数は読み取れる）を、テストが終わるまで背景で動かし、番号を
  /// `name` に書く、シェルの文。動き始めると `ready` ができる。
  private func stubbornAgent(_ gate: CommandGate, pidIn name: String) -> String {
    "(trap '' TERM; exec '\(HarnessTestSupport.fakeACPPath)' --dump-env '\(path("ready"))'"
      + " < '\(gate.path)') & \(record("$!", in: name))"
  }

  /// `pid` の子が動いていれば `together`、いなければ `alone` を出力するステップ。
  private var checkingStep: JobFields {
    Self.shell("a", "kill -0 $(cat '\(path("pid"))') 2>/dev/null && echo together || echo alone")
  }

  // MARK: - 終了

  /// 中断するのは、動いているステップのある実行だけ。待っている実行は残し、前回の終了で残したことを示す印を付けて続ける。待つ時間の
  /// 上限は、終了していた間も数える。
  func testQuittingStopsRunningRunsAndWaitingRunsContinueAtTheNextStart() throws {
    var now = JobStoreTests.base
    openRunner { now }
    let gate = try CommandGate()
    let queue: JobFields = ["concurrency": ["kind": "queue"]]
    try register("job", queue, steps: [Self.shell("a", "\(record("$$", in: "pid")); \(gate.wait)")])
    try register(
      "late", queue.merging(["waitTimeoutSeconds": 60]) { $1 }, steps: [Self.shell("a", gate.wait)])
    try register(
      "held", steps: [Self.shell("a", "true"), Self.shell("b", "true", ["dependsOn": ["a"]])])
    try register(
      "retry", steps: [Self.shell("a", "exit 1", ["retry": ["count": 1, "delaySeconds": 3600]])])
    try register("new", steps: [Self.shell("a", "true")])
    let (running, waiting) = (try start("job"), try start("job"))
    let (_, late) = (try start("late"), try start("late"))
    let (held, retry) = (try start("held"), try start("retry"))
    try runner.hold(StepAddress(run: held, step: "b"))
    awaitFile("pid")
    pumpMain(
      until: {
        (try? stored(held).status) == .held && (try? attempts(retry).first?.end) != nil
      }, "前提: 保留と、再試行までの間")

    let stopping = runner.beginShutdown()

    XCTAssertThrowsError(try start("new"), "終了を始めたら、新しく動かさない")
    let command = try pid(in: "pid")
    var isRunningAfterStop: Bool?
    Task {
      await stopping?.value
      isRunningAfterStop = kill(command, 0) == 0
    }
    pumpMain(until: { isRunningAfterStop != nil }, "止まったことが届かない")
    XCTAssertEqual(isRunningAfterStop, false, "止まる前に、止まったことにしている")
    XCTAssertEqual(
      try [running, waiting, held, retry].map { try stored($0).status },
      [.cancelled, .queued, .held, .cancelled])

    runner.close()
    try gate.open()
    now += 120
    openRunner { now }

    XCTAssertEqual(try ended(waiting).status, .succeeded)
    XCTAssertEqual(try ended(late).status, .failed)
    XCTAssertEqual(try attempts(late), [], "コマンドは動いていない")
    XCTAssertEqual(try stored(held).status, .held)
    XCTAssertEqual(
      try [running, waiting, late, held].map { try stored($0).isCarriedOver },
      [false, true, true, true])

    try runner.release(StepAddress(run: held, step: "b"))
    XCTAssertEqual(try ended(held).status, .succeeded)
  }

  // MARK: - 強制終了の後の回収

  /// 残ったプロセスを止める前に、その実行を中断にすると、リソースの空きを待っていた実行が、残ったプロセスと同時に動く。止めるときは、
  /// 後始末の時間を与える。
  func testALeftoverProcessIsStoppedBeforeTheNextRunStarts() throws {
    openRunner(isTimed: true)
    let gate = try CommandGate()
    // 起動したシェルは SIGTERM で先に終わり、SIGTERM を無視する子だけが残る。
    try register(
      "holder", Self.port,
      steps: [Self.shell("a", "\(stubbornAgent(gate, pidIn: "pid")); wait")])
    try register("next", Self.port, steps: [checkingStep])
    let holder = try start("holder")
    for name in ["pid", "ready"] { awaitFile(name) }
    let next = try start("next")
    let (leader, left) = (try runningGroup(), try pid(in: "pid"))
    defer { kill(left, SIGKILL) }
    runner.close()
    pumpMain(until: { ProcessGroupRecord(leader: leader) == nil }, "前提: 起動したシェルが終わっている")
    XCTAssertEqual(kill(left, 0), 0, "前提: 子が残っている")

    // `clock` を進めると、閉じた `runner` が張った SIGKILL の予約が走る。
    let restarted = ManualClock()
    launchRunner(clock: restarted.makeTimers().clock)
    pumpMain(until: { restarted.readings > 0 }, "残ったプロセスが終わるのを待ち始めない")
    restarted.advance(by: JobCommand.grace.kill * 0.9)
    let readings = restarted.readings
    pumpMain(until: { restarted.readings > readings + 1 }, "前提: 時刻を進めた後も待っている")
    XCTAssertEqual(kill(left, 0), 0, "猶予より前に強制終了している")
    restarted.advance(by: JobCommand.grace.kill * 0.2)
    awaitReady()

    XCTAssertEqual(try ended(next).result("a")?.output, "alone")
    let interrupted = try stored(holder)
    XCTAssertEqual(interrupted.status, .cancelled)
    let reason = try XCTUnwrap(interrupted.steps["a"]?.reason)
    XCTAssertFalse(reason.contains("\(leader)"), "止まったので、残っているとは書かない: \(reason)")
  }

  /// 回収の途中で終わると、証明に使ったプロセスが先に消えて、環境変数を読めない macOS 付属のプログラムだけが残ることがある。
  func testProcessesLeftByAnInterruptedRecoveryAreStoppedBeforeTheNextRunStarts() throws {
    openRunner(isTimed: true)
    let gate = try CommandGate()
    try register(
      "holder", Self.port,
      steps: [
        Self.shell(
          "a",
          "\(stubbornAgent(gate, pidIn: "agent")); "
            + "(trap '' TERM; touch '\(path("sleeping"))'; exec /bin/sleep 120) & "
            + "\(record("$!", in: "pid")); wait")
      ])
    try register("next", Self.port, steps: [checkingStep])
    _ = try start("holder")
    for name in ["agent", "pid", "ready", "sleeping"] { awaitFile(name) }
    let next = try start("next")
    let (leader, left) = (try runningGroup(), try pid(in: "pid"))
    defer { kill(left, SIGKILL) }
    runner.close()
    pumpMain(until: { ProcessGroupRecord(leader: leader) == nil }, "前提: 起動したシェルが終わっている")

    let interrupted = ManualClock()
    launchRunner(clock: interrupted.makeTimers().clock)
    pumpMain(until: { interrupted.readings > 0 }, "残ったプロセスが終わるのを待ち始めない")
    let agent = try pid(in: "agent")
    kill(agent, SIGKILL)
    assertGone(agent)
    XCTAssertEqual(runner.phase, .preparing, "前提: 回収の途中")
    runner.close()
    XCTAssertEqual(kill(left, 0), 0, "前提: 子が残っている")

    let restarted = ManualClock()
    launchRunner(clock: restarted.makeTimers().clock)
    pumpMain(until: { restarted.readings > 0 }, "残ったプロセスが終わるのを待ち始めない")
    restarted.advance(by: JobCommand.grace.kill * 1.1)
    awaitReady()

    XCTAssertEqual(try ended(next).result("a")?.output, "alone")
  }

  /// 空き容量を使い切っているプロセスが残ると、保存できないままになる。
  func testALeftoverProcessIsStoppedEvenIfItCannotBeSaved() throws {
    openRunner(isTimed: true)
    let gate = try CommandGate()
    try register(
      "job", steps: [Self.shell("a", "\(stubbornAgent(gate, pidIn: "pid")); wait")])
    let job = try start("job")
    for name in ["pid", "ready"] { awaitFile(name) }
    let left = try pid(in: "pid")
    defer { kill(left, SIGKILL) }
    runner.close()

    let restarted = ManualClock()
    launchRunner(clock: restarted.makeTimers().clock)
    // 閉じる前にトリガーを足すと、開くときの検査で、DB が退避される。
    var isBlocked = false
    runner.store.whenSettled {
      isBlocked =
        (try? self.execute(
          """
          CREATE TRIGGER full BEFORE UPDATE OF process_members ON step_processes
          BEGIN SELECT RAISE(ABORT, 'full'); END
          """)) != nil
    }
    pumpMain(until: { restarted.readings > 0 }, "残ったプロセスが終わるのを待ち始めない")
    restarted.advance(by: JobCommand.grace.kill * 1.1)
    awaitReady()

    XCTAssertTrue(isBlocked, "前提: 保存できない")
    assertGone(left)
    XCTAssertEqual(try stored(job).status, .cancelled)
  }

  /// 動き出す前に終わったコマンドは、何もしていないので、やり直してよい。動き出した後に終わったものと、理由で見分けられる。
  func testAnInterruptedCommandThatNeverStartedIsToldApartFromOneThatDid() throws {
    openRunner()
    let gate = try CommandGate()
    try register(
      "job", steps: [Self.shell("a", "\(record("$$", in: "pid")); \(gate.wait)")])
    try register("unstarted", steps: [Self.shell("a", "touch '\(path("ran"))'")])
    let started = try start("job")
    awaitFile("pid")
    let isClosed = DispatchSemaphore(value: 0)
    runner.launchQueue.async { isClosed.wait() }
    let unstarted = try start("unstarted")
    runner.close()
    isClosed.signal()

    openRunner()

    let runs = try [started, unstarted].map { try stored($0) }
    XCTAssertEqual(runs.map(\.status), [.cancelled, .cancelled])
    let reasons = try runs.map { try XCTUnwrap($0.steps["a"]?.reason) }
    XCTAssertNotEqual(reasons[0], reasons[1])
    XCTAssertEqual(try attempts(unstarted).map(\.end?.reason), [reasons[1]])
    XCTAssertFalse(exists("ran"))
  }

  /// 記録した番号を、無関係なプロセスが使っていることがある。止めずに、残っているかもしれないことを書いて、待っていた実行へ進む。
  /// 終了の前に中断を求めていた実行でも書く。
  func testAProcessNotProvenToBeOursIsLeftRunningAndNoted() throws {
    for isCancelled in [false, true] {
      openRunner(isTimed: true)
      let name = "holder-\(isCancelled)"
      let gate = try CommandGate(name)
      // 環境変数を空にし、記録したプロセスの開始時刻だけで見分けさせる。
      let script = path("script-\(isCancelled)")
      try "trap '' TERM; \(record("$$", in: "pid-\(isCancelled)")); \(gate.wait)\n"
        .write(toFile: script, atomically: true, encoding: .utf8)
      try register(
        name, Self.port, steps: [Self.shell("a", "exec /usr/bin/env -i /bin/bash '\(script)'")])
      try register("next", Self.port, steps: [Self.shell("a", "true")])
      let holder = try start(name)
      awaitFile("pid-\(isCancelled)")
      let next = try start("next")
      let group = try runningGroup()
      defer { kill(group, SIGKILL) }
      if isCancelled { try runner.cancel(holder) }
      try execute(
        """
        UPDATE step_processes SET process_members = json_set(
          process_members, '$[0].startedAt', process_members ->> '$[0].startedAt' - 1)
        """)
      runner.close()

      openRunner()

      XCTAssertEqual(try ended(next).status, .succeeded, name)
      XCTAssertEqual(kill(group, 0), 0, "\(name): 無関係かもしれないプロセスを止めている")
      let interrupted = try stored(holder)
      XCTAssertEqual(interrupted.status, .cancelled, name)
      let reason = try XCTUnwrap(interrupted.steps["a"]?.reason, name)
      XCTAssertTrue(reason.contains("\(group)"), reason)
      runner.close()
    }
  }

  /// 続けられない実行が 1 つあっても、ほかの実行は続く。
  func testRunsThatCannotContinueAreCancelledWithoutRunning() throws {
    openRunner()
    let gate = try CommandGate()
    let removed = UUID()
    folders[removed] = folders[Self.workspace]
    try register("holder", Self.port, steps: [Self.shell("a", gate.wait)])
    for (id, workspace) in [
      ("orphan", removed), ("unreadable", Self.workspace), ("kept", Self.workspace),
    ] {
      try register(
        id, Self.port, steps: [Self.shell("a", "touch '\(path(id))'")], in: workspace)
    }
    _ = try start("holder")
    let orphan = try runner.start(JobKey(workspace: removed, id: "orphan"))
    let (unreadable, kept) = (try start("unreadable"), try start("kept"))
    try execute("UPDATE runs SET definition_json = '{}' WHERE job_id = 'unreadable'")
    runner.close()
    folders[removed] = nil

    openRunner()

    XCTAssertEqual(try ended(kept).status, .succeeded)
    for (id, name) in [(orphan, "orphan"), (unreadable, "unreadable")] {
      let run = try XCTUnwrap(runner.store.run(id), name)
      XCTAssertEqual(run.status, .cancelled, name)
      XCTAssertNotNil(run.reason, name)
      XCTAssertFalse(exists(name), name)
    }
  }
}
