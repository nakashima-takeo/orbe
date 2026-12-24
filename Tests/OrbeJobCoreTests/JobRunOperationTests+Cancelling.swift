import OrbeJobCore
import XCTest

/// 実行の中断と、中断した実行の一部だけのやり直し。
extension JobRunOperationTests {
  func testACancelledRunEndsWhenItsRunningStepsStop() throws {
    var runner = FakeJobRunner()
    let run = try runner.start(
      Fixture.job(steps: [
        Fixture.command("bad"), Fixture.command("a"),
        Fixture.command("b", ["resources": ["port"]]),
        Fixture.command("next", ["dependsOn": ["a"]]),
      ]))
    let other = try runner.start(Fixture.job(["id": "other", "resources": ["port"]]))
    runner.finish(run, "bad", .failed)
    try runner.operate(run) { try $0.cancel(reason: "user") }
    XCTAssertEqual(
      runner.statuses(run),
      ["bad": .failed, "a": .running, "b": .running, "next": .cancelled])
    XCTAssertEqual(
      runner.active.stepsToStop, ["a", "b"].map { StepAddress(run: run, step: $0) })
    assertRefused(runner[run]) { try $0.rerun(from: ["bad"]) }
    assertRefused(runner[run]) { try $0.forceSucceed("bad") }

    runner.finish(run, "a")
    XCTAssertEqual(runner[run].status, .running)
    XCTAssertEqual(runner[other].status, .queued, "止まるまでは、リソースを手放さない")
    runner.finish(run, "b", .failed)
    XCTAssertEqual(
      runner.statuses(run),
      ["bad": .failed, "a": .succeeded, "b": .cancelled, "next": .cancelled])
    XCTAssertEqual(runner[run].status, .cancelled)
    XCTAssertEqual(runner[run].reason, "user")
    XCTAssertEqual(runner[other].status, .running)
    assertRefused(runner[run]) { try $0.cancel() }

    try runner.operate(run) { XCTAssertEqual(try $0.rerun(), ["bad", "b", "next"]) }
    XCTAssertNil(runner[run].reason)
    XCTAssertEqual(runner.active.stepsToStop, [], "やり直したステップを止めない")
    runner.finish(run, "bad")
    runner.finish(other, "a")
    XCTAssertEqual(
      runner.statuses(run), ["bad": .succeeded, "a": .succeeded, "b": .running, "next": .running])
  }

  /// 固まった処理を止めた後も、原因を調べたり、後続が参照したりできる。
  func testAStepStoppedByCancellationKeepsItsOutput() throws {
    var runner = FakeJobRunner()
    let run = try runner.start(
      Fixture.job(steps: [
        Fixture.command("a"),
        Fixture.command("b", ["dependsOn": ["a"], "when": "steps.a.output == 'log'"]),
      ]))
    try runner.operate(run) { try $0.cancel() }
    runner.finish(run, "a", .failed, output: "log")
    XCTAssertEqual(
      runner[run].steps["a"]?.state,
      .cancelled(.init(status: .failed, exitCode: 1, output: "log")))

    try runner.operate(run) { try $0.forceSucceed("a") }
    XCTAssertEqual(runner.statuses(run), ["a": .succeeded, "b": .running])
  }

  /// 中断のままの先行ステップを待ち続けると、実行が終わらない。
  func testAStepAfterAStepLeftCancelledStaysCancelled() throws {
    var runner = FakeJobRunner()
    let run = try runner.start(
      Fixture.job(steps: [
        Fixture.command("a"), Fixture.command("b"),
        Fixture.command("both", ["dependsOn": ["a", "b"]]),
        Fixture.command("either", ["dependsOn": ["a", "b"], "join": "any"]),
        Fixture.command("settled", ["dependsOn": ["a", "b"], "join": "allSettled"]),
      ]))
    try runner.operate(run) { try $0.cancel(reason: "user") }
    runner.finish(run, "a", .failed)
    runner.finish(run, "b", .failed)
    assertRefused(runner[run]) { try $0.rerun(from: ["settled"]) }

    try runner.operate(run) { try $0.rerun(from: ["a"]) }
    runner.finish(run, "a")
    XCTAssertEqual(
      runner.statuses(run),
      [
        "a": .succeeded, "b": .cancelled, "both": .cancelled, "either": .running,
        "settled": .cancelled,
      ])
    runner.finish(run, "either")
    XCTAssertEqual(runner[run].status, .cancelled)
    XCTAssertEqual(runner[run].reason, "user", "中断のまま終わった実行の理由は残す")
  }
}
