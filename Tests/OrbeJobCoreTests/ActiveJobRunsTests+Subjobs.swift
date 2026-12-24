import OrbeJobCore
import XCTest

/// `subjob` で呼ばれた実行——呼んだ実行との連動・やり直し・リソース。
extension ActiveJobRunsTests {
  /// `job` を呼び、成功したら `end`、失敗したら `fix` へ進むジョブ。
  private func caller(
    _ id: String, calling job: String, _ fields: Fields = [:], step: Fields = [:]
  ) -> Fields {
    Fixture.job(
      fields.merging(["id": id]) { $1 },
      steps: [
        Fixture.subjob("call", job, step), Fixture.command("end", ["dependsOn": ["call"]]),
        Fixture.command("fix", ["dependsOn": ["call"], "on": "failed"]),
      ])
  }

  /// テストが成功したら公開するジョブ。
  private static let inner = Fixture.job(
    ["id": "inner"],
    steps: [Fixture.command("test"), Fixture.command("deploy", ["dependsOn": ["test"]])])

  func testTheCallingStepFollowsTheCalledRun() throws {
    let cases: [(StepOutcome, [String: JobRunStatus])] = [
      (.succeeded, ["call": .succeeded, "end": .running, "fix": .skipped]),
      (.failed, ["call": .failed, "end": .skipped, "fix": .running]),
    ]
    for (outcome, expected) in cases {
      var runner = FakeJobRunner()
      let outer = try runner.start(caller("outer", calling: "inner"))
      let inner = try runner.call(Self.inner, from: StepAddress(run: outer, step: "call"))
      try runner.operate(inner) { $0.setWaitingInput(true, "test") }
      XCTAssertEqual(runner[outer].status, .waitingInput)
      runner.finish(inner, "test")
      XCTAssertEqual(runner[outer].status, .running)
      runner.finish(inner, "deploy", outcome)
      XCTAssertEqual(runner.statuses(outer), expected)
    }
  }

  func testCancellingTheOutermostRunStopsEveryRunItCalled() throws {
    var runner = FakeJobRunner()
    let outer = try runner.start(caller("outer", calling: "middle"))
    let middle = try runner.call(
      caller("middle", calling: "inner"), from: StepAddress(run: outer, step: "call"))
    let inner = try runner.call(Self.inner, from: StepAddress(run: middle, step: "call"))
    try runner.operate(outer) { try $0.cancel(reason: "user") }
    XCTAssertEqual(
      runner.active.stepsToStop, [StepAddress(run: inner, step: "test")],
      "呼ぶステップは、呼ばれた実行が止まれば終わる")
    runner.finish(inner, "test", .failed)
    for run in [outer, middle, inner] {
      XCTAssertEqual(runner[run].status, .cancelled)
      XCTAssertEqual(runner[run].reason, "user")
    }
  }

  /// 始めた直後に Orbe が強制終了すると、ジョブを呼んでいないステップが残る。止める対象から漏れると、実行が終わらず、以後の
  /// 回も起動しない。
  func testAStepThatHasNotCalledItsJobYetIsStoppedToo() throws {
    var runner = FakeJobRunner()
    let outer = try runner.start(caller("outer", calling: "inner"))
    try runner.operate(outer) { try $0.cancel() }
    XCTAssertEqual(runner.active.stepsToStop, [StepAddress(run: outer, step: "call")])
    runner.finish(outer, "call", .failed)
    XCTAssertEqual(runner[outer].status, .cancelled)
  }

  /// 1 つずつ中断すると、呼んだ実行と一緒に終わった実行を、もう一度中断しようとして異常終了する。
  func testCancellingAllRunsTogetherEndsCallersAndTheRunsTheyCalled() throws {
    var runner = FakeJobRunner()
    let port = try runner.start(Self.port)
    let outer = try runner.start(caller("outer", calling: "inner"))
    let inner = try runner.call(
      Fixture.job(["id": "inner", "resources": ["port"]]),
      from: StepAddress(run: outer, step: "call"))
    runner.cancelAll(reason: "quit")
    XCTAssertEqual([outer, inner].map { runner[$0].status }, [.cancelled, .cancelled])
    XCTAssertEqual(runner.active.runs.map(\.id), [port])
  }

  /// `subjob` のステップの時間切れに使う。
  func testCancellingOnlyTheCalledRunFailsTheCallingStep() throws {
    var runner = FakeJobRunner()
    let outer = try runner.start(caller("outer", calling: "inner"))
    let inner = try runner.call(Self.inner, from: StepAddress(run: outer, step: "call"))
    try runner.operate(inner) { try $0.cancel(reason: "timed out") }
    runner.finish(inner, "test", .failed)
    XCTAssertEqual(
      runner.statuses(outer), ["call": .failed, "end": .skipped, "fix": .running])
    XCTAssertEqual(runner[outer].steps["call"]?.reason, "timed out")
  }

  /// 上限は、呼ばれたジョブの定義の値で数える。
  func testACalledRunThatWaitsPastItsLimitFailsTheCallingStep() throws {
    var runner = FakeJobRunner()
    _ = try runner.start(Self.port)
    let outer = try runner.start(caller("outer", calling: "inner"))
    _ = try runner.call(
      Fixture.job(["id": "inner", "resources": ["port"], "waitTimeoutSeconds": 60]),
      from: StepAddress(run: outer, step: "call"))
    runner.wait(60)
    XCTAssertEqual(
      runner.statuses(outer), ["call": .failed, "end": .skipped, "fix": .running])
    let reason = try XCTUnwrap(runner[outer].steps["call"]?.reason)
    XCTAssertTrue(reason.contains("port"), reason)
  }

  // MARK: やり直し

  func testRerunningTheFailuresResumesTheCalledRunWhereItFailed() throws {
    var runner = FakeJobRunner()
    let outer = try runner.start(caller("outer", calling: "inner"))
    let call = StepAddress(run: outer, step: "call")
    let inner = try runner.call(Self.inner, from: call)
    runner.finish(inner, "test", output: "log")
    runner.finish(inner, "deploy", .failed)
    runner.finish(outer, "fix")

    try runner.operate(outer) { try $0.rerun() }
    XCTAssertEqual(runner.started, [call])
    XCTAssertEqual(runner[outer].steps["call"]?.calledRun, inner)
    try runner.call(runner[inner])
    XCTAssertEqual(runner.started, [StepAddress(run: inner, step: "deploy")])
    XCTAssertEqual(runner[inner].values.steps["test"]?.output, "log")
    runner.finish(inner, "deploy")
    XCTAssertEqual(
      runner.statuses(outer), ["call": .succeeded, "end": .running, "fix": .skipped])
  }

  /// 前の実行の途中から続けると、直した内容が、呼ばれたジョブの先頭のステップに届かない。
  func testRerunningTheCallOrAStepBeforeItCallsTheJobFromTheBeginning() throws {
    let reruns: [(JobRun) -> Set<String>?] = [
      { _ in ["call"] }, { _ in ["prepare"] }, { _ in nil },
    ]
    for (index, steps) in reruns.enumerated() {
      var runner = FakeJobRunner()
      let outer = try runner.start(
        Fixture.job(
          ["id": "outer"],
          steps: [
            Fixture.command("prepare"),
            Fixture.subjob("call", "inner", ["dependsOn": ["prepare"], "on": "any"]),
          ]))
      runner.finish(outer, "prepare", .failed)
      let inner = try runner.call(Self.inner, from: StepAddress(run: outer, step: "call"))
      runner.finish(inner, "test", .failed)
      XCTAssertEqual(runner[outer].steps["call"]?.calledRun, inner)
      try runner.operate(outer) { try $0.rerun(from: steps($0)) }
      XCTAssertNil(runner[outer].steps["call"]?.calledRun, "\(index)")
    }
  }

  /// 呼んだ実行は、呼ばれた実行の結果を使って、先へ進んでいる。
  func testAnEndedCalledRunCannotBeResumedOnItsOwn() throws {
    var runner = FakeJobRunner()
    let outer = try runner.start(caller("outer", calling: "inner"))
    let inner = try runner.call(Self.inner, from: StepAddress(run: outer, step: "call"))
    runner.finish(inner, "test", .failed)
    assertRefused(runner[inner]) { try $0.rerun() }
    assertRefused(runner[inner]) { try $0.forceSucceed("test") }
  }

  // MARK: 多重起動とリソース

  func testCalledRunsAreNotCountedInConcurrency() throws {
    var runner = FakeJobRunner()
    let alone = try runner.start(Self.inner)
    let outer = try runner.start(caller("outer", calling: "inner"))
    let called = try runner.call(Self.inner, from: StepAddress(run: outer, step: "call"))
    XCTAssertEqual(runner[called].status, .running)
    XCTAssertTrue(runner.active.hasRun(of: runner[called].job))
    runner.finish(alone, "test", .failed)
    XCTAssertFalse(runner.active.hasRun(of: runner[called].job))
    let again = try runner.start(Self.inner)
    XCTAssertEqual(runner[again].status, .running)
  }

  /// 全体の容量から確保しようとすると、呼んだ実行が確保した分を待ち続ける。
  func testACalledRunUsesTheResourcesItsCallerHolds() throws {
    let port: Fields = ["resources": ["port"]]
    let cases: [(Fields, Fields)] = [(port, [:]), ([:], port), (port, port)]
    for (index, (ofJob, ofStep)) in cases.enumerated() {
      var runner = FakeJobRunner()
      let outer = try runner.start(
        caller("outer", calling: "middle", ofJob, step: ofStep))
      let middle = try runner.call(
        caller("middle", calling: "inner"), from: StepAddress(run: outer, step: "call"))
      let inner = try runner.call(
        Fixture.job(
          ["id": "inner", "resources": ["port"]], steps: [Fixture.command("a", port)]),
        from: StepAddress(run: middle, step: "call"))
      XCTAssertEqual(runner.started, [StepAddress(run: inner, step: "a")], "\(index)")
    }
  }

  /// 呼ぶ側が始まった後に、呼ばれるジョブの定義が変わると起こる。待たせると、空くことが無い。
  func testACallForAResourceTheCallerDoesNotHoldIsRefused() throws {
    var runner = FakeJobRunner()
    let outer = try runner.start(caller("outer", calling: "inner", ["resources": ["port"]]))
    let inner = try Fixture.run(
      Fixture.job(["id": "inner"], steps: [Fixture.command("a", ["resources": ["gpu"]])]),
      calledBy: StepAddress(run: outer, step: "call"))
    assertRefused(runner.active) { try $0.call(inner) }
  }

  /// 呼ばれた実行を後回しにすると、先に始まった実行が、後から来た実行を待つ。
  func testACalledRunTakesResourcesInTheOrderOfItsOutermostRun() throws {
    var runner = FakeJobRunner()
    let port = try runner.start(Fixture.job(["id": "port", "resources": ["port"]]))
    let outer = try runner.start(caller("outer", calling: "inner"))
    let later = try runner.start(Fixture.job(["id": "later", "resources": ["port"]]))
    let inner = try runner.call(
      Fixture.job(["id": "inner", "resources": ["port"]]),
      from: StepAddress(run: outer, step: "call"))
    XCTAssertEqual([inner, later].map { runner[$0].status }, [.queued, .queued])
    runner.finish(port, "a")
    XCTAssertEqual([inner, later].map { runner[$0].status }, [.running, .queued])
  }
}
