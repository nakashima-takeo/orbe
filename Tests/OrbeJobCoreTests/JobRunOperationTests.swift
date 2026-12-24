import OrbeJobCore
import XCTest

/// 実行とステップへの運用操作——保留・スキップ・強制正常・途中からのやり直し・中断。
///
/// 壊れると何が起きるか。スキップしたはずの公開のステップが、やり直しで動く。成功した長い処理まで、やり直しで動く。
/// 動いている処理を残したまま、実行が終わったことになる。拒否された操作が、実行を途中まで変えて残す。
final class JobRunOperationTests: XCTestCase {
  private typealias Operation = (inout JobRun) throws -> Void

  /// テストが成功したら公開し、公開が成功したら報告する。
  private static let release = Fixture.job(steps: [
    Fixture.command("test"), Fixture.command("deploy", ["dependsOn": ["test"]]),
    Fixture.command("report", ["dependsOn": ["deploy"]]),
  ])

  // MARK: 始まる前のステップ

  /// 付けたときに終わったことにすると、テストが動いている間に報告が始まる。
  func testAStepMarkedInAdvanceKeepsItsPlaceInTheOrder() throws {
    let cases: [(Operation, [String: JobRunStatus])] = [
      ({ try $0.skip("deploy") }, ["test": .succeeded, "deploy": .skipped, "report": .skipped]),
      (
        { try $0.forceSucceed("deploy") },
        ["test": .succeeded, "deploy": .succeeded, "report": .running]
      ),
      ({ try $0.hold("deploy") }, ["test": .succeeded, "deploy": .held, "report": .planned]),
    ]
    for (mark, expected) in cases {
      var runner = FakeJobRunner()
      let run = try runner.start(Self.release)
      try runner.operate(run, mark)
      XCTAssertEqual(runner.started, [], "\(expected)")
      XCTAssertEqual(runner.statuses(run)["report"], .planned, "\(expected)")
      runner.finish(run, "test")
      XCTAssertEqual(runner.statuses(run), expected)
      XCTAssertFalse(runner.started.contains(StepAddress(run: run, step: "deploy")))
    }
  }

  func testReleasingAStepLetsItRun() throws {
    let marks: [Operation] = [
      { try $0.hold("deploy") }, { try $0.skip("deploy") }, { try $0.forceSucceed("deploy") },
    ]
    for (index, mark) in marks.enumerated() {
      var runner = FakeJobRunner()
      let run = try runner.start(Self.release)
      try runner.operate(run, mark)
      try runner.operate(run) { try $0.release("deploy") }
      runner.finish(run, "test")
      XCTAssertEqual(runner.statuses(run)["deploy"], .running, "\(index)")
    }

    var runner = FakeJobRunner()
    let run = try runner.start(Self.release)
    try runner.operate(run) { try $0.hold("deploy") }
    runner.finish(run, "test")
    try runner.operate(run) { try $0.release("deploy") }
    XCTAssertEqual(runner.started, [StepAddress(run: run, step: "deploy")])
  }

  func testAnotherMarkReplacesTheOneOnAStepAndTheSameOneIsRefused() throws {
    let marks: [(Operation, JobRunStatus)] = [
      ({ try $0.hold("deploy") }, .held), ({ try $0.skip("deploy") }, .skipped),
      ({ try $0.forceSucceed("deploy") }, .succeeded),
    ]
    for (first, (mark, status)) in marks.enumerated() {
      for (second, (replacement, replaced)) in marks.enumerated() {
        var runner = FakeJobRunner()
        let run = try runner.start(Self.release)
        try runner.operate(run, mark)
        if first == second {
          assertRefused(runner[run], "\(status)", replacement)
        } else {
          try runner.operate(run, replacement)
          runner.finish(run, "test")
          XCTAssertEqual(runner.statuses(run)["deploy"], replaced, "\(status) の置き換え")
        }
      }
    }
  }

  func testAForcedStepStillFollowsItsConditions() throws {
    var runner = FakeJobRunner()
    let failing = try runner.start(Self.release)
    try runner.operate(failing) { try $0.forceSucceed("deploy") }
    runner.finish(failing, "test", .failed)
    XCTAssertEqual(
      runner.statuses(failing), ["test": .failed, "deploy": .skipped, "report": .skipped])

    let unchanged = try runner.start(
      Fixture.job(steps: [
        Fixture.command("test"),
        Fixture.command(
          "deploy", ["dependsOn": ["test"], "when": "steps.test.output == 'changed'"]),
      ]))
    try runner.operate(unchanged) { try $0.forceSucceed("deploy") }
    runner.finish(unchanged, "test", output: "same")
    XCTAssertEqual(runner.statuses(unchanged)["deploy"], .skipped)
  }

  /// 動かしていない処理を、後続の `when` や履歴が、正常に終わったものと取り違えない。
  func testAStepForcedWithoutRunningIsToldApartFromOneThatSucceeded() throws {
    var runner = FakeJobRunner()
    let run = try runner.start(Self.release)
    try runner.operate(run) { try $0.forceSucceed("deploy") }
    runner.finish(run, "test")
    XCTAssertEqual(runner[run].values.steps["deploy"], .init(status: .succeeded))
    XCTAssertEqual(
      runner[run].steps.filter(\.value.isForced).map(\.key), ["deploy"])

    runner.finish(run, "report")
    try runner.operate(run) { try $0.rerun(from: ["deploy"]) }
    XCTAssertEqual(runner[run].steps["deploy"], StepRun(state: .running), "実際に動かした結果になる")
  }

  func testMarksTakeEffectAtOnceOnAStepWaitingForAResource() throws {
    let cases: [(Operation, [String: JobRunStatus])] = [
      ({ try $0.skip("deploy") }, ["deploy": .skipped, "report": .skipped]),
      ({ try $0.forceSucceed("deploy") }, ["deploy": .succeeded, "report": .running]),
      ({ try $0.hold("deploy") }, ["deploy": .held, "report": .planned]),
    ]
    for (mark, expected) in cases {
      var runner = FakeJobRunner()
      let other = try runner.start(Fixture.job(["id": "other", "resources": ["port"]]))
      let run = try runner.start(
        Fixture.job(steps: [
          Fixture.command("deploy", ["resources": ["port"]]),
          Fixture.command("report", ["dependsOn": ["deploy"]]),
        ]))
      try runner.operate(run, mark)
      XCTAssertEqual(runner.statuses(run), expected)
      runner.finish(other, "a")
      XCTAssertEqual(runner.statuses(run), expected, "空いても始まらない")
    }
  }

  func testOnlyAStepThatHasNotStartedCanBeMarked() throws {
    var runner = FakeJobRunner()
    let run = try runner.start(Self.release)
    try runner.operate(run) { try $0.hold("report") }
    let running = runner[run]
    for step in ["test", "unknown"] {
      assertRefused(running) { try $0.hold(step) }
      assertRefused(running) { try $0.skip(step) }
      assertRefused(running) { try $0.forceSucceed(step) }
      assertRefused(running) { try $0.release(step) }
    }
    assertRefused(running) { try $0.release("deploy") }

    runner.finish(run, "test", .failed)
    assertRefused(runner[run]) { try $0.skip("deploy") }
    assertRefused(runner[run]) { try $0.release("report") }
  }

  // MARK: 途中からのやり直し

  func testARerunRunsOnlyTheFailedStepAndItsFollowers() throws {
    var runner = FakeJobRunner()
    let run = try runner.start(
      Fixture.job(steps: [
        Fixture.command("build"), Fixture.command("lint"),
        Fixture.command("deploy", ["dependsOn": ["build"]]),
        Fixture.command("report", ["dependsOn": ["deploy"]]),
        Fixture.command("archive", ["dependsOn": ["report"]]),
      ]))
    runner.finish(run, "build", output: "log")
    runner.finish(run, "lint")
    runner.finish(run, "deploy", .failed)
    let failed = runner[run]
    XCTAssertEqual(failed.status, .failed)

    try runner.operate(run) {
      XCTAssertEqual(try $0.rerun(), ["deploy", "report", "archive"], "間接の後続も含む")
    }
    XCTAssertEqual(runner.started, [StepAddress(run: run, step: "deploy")])
    for step in ["build", "lint"] {
      XCTAssertEqual(runner[run].steps[step], failed.steps[step], step)
    }
    for step in ["deploy", "report", "archive"] { runner.finish(run, step) }
    XCTAssertEqual(runner[run].status, .succeeded)
  }

  /// 受け付けからやり直すと、動いているステップを残したまま、先に待つ実行へリソースを渡す。
  func testAnUnfinishedRunKeepsItsResourcesWhileItsFailedStepIsRerun() throws {
    var runner = FakeJobRunner()
    let sim = try runner.start(Fixture.job(["id": "sim", "resources": ["sim"]]))
    let both = try runner.start(Fixture.job(["id": "both", "resources": ["sim", "port"]]))
    let run = try runner.start(
      Fixture.job(["resources": ["port"]], steps: [Fixture.command("a"), Fixture.command("b")]))
    runner.finish(sim, "a")
    runner.finish(run, "a", .failed)
    try runner.operate(run) { try $0.rerun() }
    XCTAssertEqual(runner.statuses(run), ["a": .running, "b": .running])
    XCTAssertEqual(runner[both].status, .queued)
  }

  func testARerunWithoutAStepTakesEveryFailureThatFailsTheRun() throws {
    var runner = FakeJobRunner()
    let run = try runner.start(
      Fixture.job(steps: [
        Fixture.command("a"), Fixture.command("b"), Fixture.command("c", ["allowFailure": true]),
        Fixture.command("fix", ["dependsOn": ["c"], "on": "failed"]),
      ]))
    for step in ["a", "b", "c"] { runner.finish(run, step, .failed) }
    runner.finish(run, "fix")
    try runner.operate(run) { XCTAssertEqual(try $0.rerun(), ["a", "b"]) }
    runner.finish(run, "a")
    runner.finish(run, "b")
    XCTAssertEqual(runner.statuses(run)["c"], .failed)
    assertRefused(runner[run]) { try $0.rerun() }
  }

  /// 未着手に戻しても始まらないステップと、動いているステップからは、やり直せない。
  func testARerunFromAStepRequiresThatItCanStart() throws {
    var runner = FakeJobRunner()
    let run = try runner.start(Self.release)
    runner.finish(run, "test", .failed)
    assertRefused(runner[run]) { try $0.rerun(from: ["deploy"]) }
    assertRefused(runner[run]) { try $0.rerun(from: ["unknown"]) }

    try runner.operate(run) { try $0.rerun(from: ["test", "deploy"]) }
    assertRefused(runner[run]) { try $0.rerun(from: ["deploy"]) }
    for step in ["test", "deploy", "report"] { runner.finish(run, step) }

    try runner.operate(run) { XCTAssertEqual(try $0.rerun(from: ["report"]), ["report"]) }
    XCTAssertEqual(
      runner.statuses(run), ["test": .succeeded, "deploy": .succeeded, "report": .running])
    assertRefused(runner[run]) { try $0.rerun(from: ["report"]) }
    assertRefused(runner[run]) { try $0.rerun(from: ["test"]) }
  }

  func testMarksSurviveARerunExceptOnTheStepItNames() throws {
    var runner = FakeJobRunner()
    let run = try runner.start(Self.release)
    try runner.operate(run) { try $0.skip("deploy") }
    runner.finish(run, "test", .failed)
    try runner.operate(run) { try $0.rerun() }
    runner.finish(run, "test")
    XCTAssertEqual(
      runner.statuses(run), ["test": .succeeded, "deploy": .skipped, "report": .skipped])

    try runner.operate(run) { try $0.rerun(from: ["deploy"]) }
    XCTAssertEqual(runner.statuses(run)["deploy"], .running)
  }

  // MARK: 終わったステップの強制正常

  func testForcingAnEndedStepContinuesWithItsFollowers() throws {
    let endings: [(JobRunStatus, (inout FakeJobRunner, UUID) throws -> Void)] = [
      (
        .failed,
        { runner, run in
          runner.finish(run, "test")
          runner.finish(run, "deploy", .failed, output: "log")
        }
      ),
      (
        .skipped,
        { runner, run in
          try runner.operate(run) { try $0.skip("deploy") }
          runner.finish(run, "test")
        }
      ),
      (
        .cancelled,
        { runner, run in
          try runner.operate(run) { try $0.cancel() }
          runner.finish(run, "test")
        }
      ),
    ]
    for (ending, end) in endings {
      var runner = FakeJobRunner()
      let run = try runner.start(Self.release)
      try end(&runner, run)
      XCTAssertEqual(runner.statuses(run)["deploy"], ending)
      try runner.operate(run) { XCTAssertEqual(try $0.forceSucceed("deploy"), ["report"]) }
      XCTAssertEqual(
        runner.statuses(run), ["test": .succeeded, "deploy": .succeeded, "report": .running])
      if ending == .failed {
        XCTAssertEqual(
          runner[run].values.steps["deploy"],
          .init(status: .succeeded, exitCode: 1, output: "log"), "後続が参照する出力は残す")
      }
      XCTAssertEqual(runner[run].steps["deploy"]?.isForced, true, "\(ending)")
      runner.finish(run, "report")
      XCTAssertEqual(runner[run].status, .succeeded, "\(ending)")
    }
  }

  func testForcingAFailureUndoesItsRecovery() throws {
    var runner = FakeJobRunner()
    let run = try runner.start(
      Fixture.job(steps: [
        Fixture.command("test"), Fixture.command("fix", ["dependsOn": ["test"], "on": "failed"]),
        Fixture.command("deploy", ["dependsOn": ["test"]]),
      ]))
    runner.finish(run, "test", .failed)
    assertRefused(runner[run]) { try $0.forceSucceed("test") }

    runner.finish(run, "fix")
    try runner.operate(run) { try $0.forceSucceed("test") }
    XCTAssertEqual(
      runner.statuses(run), ["test": .succeeded, "fix": .skipped, "deploy": .running])
    runner.finish(run, "deploy")
    assertRefused(runner[run]) { try $0.forceSucceed("test") }
  }
}
