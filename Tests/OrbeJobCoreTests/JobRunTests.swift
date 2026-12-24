import OrbeJobCore
import XCTest

/// 1 回の実行の進み方——先行ステップの終わり方から、次に始めるステップと、実行全体の状態を決める。
///
/// 壊れると何が起きるか。テストが失敗したのに、公開のステップが動く。失敗を直すステップが動かない。
/// 終わらない実行が残り、次の回が起動しない。失敗した実行が、成功したと伝わる。
final class JobRunTests: XCTestCase {
  /// 先行ステップの `a` と `b` が、渡した終わり方をした実行。
  private func play(
    _ steps: [Fields], ending outcomes: [String: StepOutcome]
  ) throws -> (FakeJobRunner, UUID) {
    var runner = FakeJobRunner()
    var run = try Fixture.run(Fixture.job(steps: steps))
    for (id, outcome) in outcomes where outcome == .skipped { try run.skip(id) }
    XCTAssertTrue(runner.submit(run))
    for id in ["a", "b"] {
      if let outcome = outcomes[id], outcome != .skipped { runner.finish(run.id, id, outcome) }
    }
    return (runner, run.id)
  }

  func testJoinAndOnDecideWhetherAStepStarts() throws {
    let cases = [
      ("all", "succeeded" as String?, StepOutcome.succeeded, StepOutcome.succeeded, true),
      ("all", "succeeded", .succeeded, .failed, false),
      ("all", "succeeded", .succeeded, .skipped, false),
      ("all", "failed", .failed, .failed, true),
      ("all", "failed", .failed, .succeeded, false),
      ("all", "any", .succeeded, .failed, true),
      ("all", "any", .succeeded, .skipped, false),
      ("any", "succeeded", .failed, .succeeded, true),
      ("any", "succeeded", .failed, .skipped, false),
      ("any", "failed", .succeeded, .failed, true),
      ("any", "failed", .succeeded, .skipped, false),
      ("any", "any", .skipped, .failed, true),
      ("any", "any", .skipped, .skipped, false),
      ("allSettled", nil, .succeeded, .failed, true),
      ("allSettled", nil, .skipped, .skipped, true),
    ]
    for (join, on, a, b, starts) in cases {
      var fields: Fields = ["dependsOn": ["a", "b"], "join": join]
      fields["on"] = on
      let (runner, run) = try play(
        [Fixture.command("a"), Fixture.command("b"), Fixture.command("next", fields)],
        ending: ["a": a, "b": b])
      XCTAssertEqual(
        runner.statuses(run)["next"], starts ? .running : .skipped,
        "\(join) \(on ?? "") \(a) \(b)")
    }
  }

  func testOnlyAnAnyJoinStartsBeforeEveryPrecedingStepEnds() throws {
    var runner = FakeJobRunner()
    let joins = ["all", "any", "allSettled"].map {
      Fixture.command($0, ["dependsOn": ["a", "b"], "join": $0])
    }
    let run = try runner.start(
      Fixture.job(steps: [Fixture.command("a"), Fixture.command("b")] + joins))
    runner.finish(run, "a")
    XCTAssertEqual(runner.started, [StepAddress(run: run, step: "any")])
    runner.finish(run, "b")
    XCTAssertEqual(
      runner.started,
      [StepAddress(run: run, step: "all"), StepAddress(run: run, step: "allSettled")])
  }

  /// 後続を先に書いた定義でも、同じように進む。
  func testASkippedStepSkipsItsFollowersExceptAllSettled() throws {
    let steps = [
      Fixture.command("cleanup", ["dependsOn": ["report"], "join": "allSettled"]),
      Fixture.command("report", ["dependsOn": ["deploy"], "on": "any"]),
      Fixture.command(
        "deploy", ["dependsOn": ["test"], "when": "steps.test.output == 'changed'"]),
      Fixture.command("test"),
    ]
    var runner = FakeJobRunner()
    let changed = try runner.start(Fixture.job(["id": "changed"], steps: steps))
    runner.finish(changed, "test", output: "changed")
    XCTAssertEqual(
      runner.statuses(changed),
      ["test": .succeeded, "deploy": .running, "report": .planned, "cleanup": .planned])

    let same = try runner.start(Fixture.job(["id": "same"], steps: steps))
    runner.finish(same, "test", output: "same")
    XCTAssertEqual(
      runner.statuses(same),
      ["test": .succeeded, "deploy": .skipped, "report": .skipped, "cleanup": .running])
  }

  /// これから決まる状態を「無い」とみなすと、先行ステップを後に書いた定義だけ、後続が動かない。
  func testAConditionSeesHowPrecedingStepsEndedWhateverOrderTheyAreWrittenIn() throws {
    let steps = [
      Fixture.command("test"), Fixture.command("fix", ["dependsOn": ["test"], "on": "failed"]),
      Fixture.command(
        "deploy",
        ["dependsOn": ["test", "fix"], "join": "any", "when": "steps.fix.status == 'skipped'"]),
    ]
    for steps in [steps, steps.reversed()] {
      var runner = FakeJobRunner()
      let run = try runner.start(Fixture.job(steps: steps))
      runner.finish(run, "test")
      XCTAssertEqual(
        runner.statuses(run), ["test": .succeeded, "fix": .skipped, "deploy": .running])
    }
  }

  /// 誤りをスキップにすると、動かなかった原因が残らない。
  func testAConditionThatCannotBeEvaluatedFailsTheStep() throws {
    var runner = FakeJobRunner()
    let run = try runner.start(
      Fixture.job(steps: [
        Fixture.command("a"),
        Fixture.command("b", ["dependsOn": ["a"], "when": "steps.a.json.count > 1"]),
        Fixture.command("fix", ["dependsOn": ["b"], "on": "failed"]),
      ]))
    runner.finish(run, "a")
    XCTAssertEqual(runner.statuses(run), ["a": .succeeded, "b": .failed, "fix": .running])
    let reason = try XCTUnwrap(runner[run].steps["b"]?.reason)
    XCTAssertTrue(reason.contains("steps.a.json.count"), reason)
  }

  func testARunFailsOnlyWhenAStepThatMustNotFailFails() throws {
    let cases: [([String: StepOutcome], JobRunStatus)] = [
      (["a": .succeeded, "b": .failed], .succeeded), (["a": .failed, "b": .succeeded], .failed),
      (["a": .skipped, "b": .skipped], .succeeded),
    ]
    for (outcomes, expected) in cases {
      let (runner, run) = try play(
        [Fixture.command("a"), Fixture.command("b", ["allowFailure": true])], ending: outcomes)
      XCTAssertEqual(runner[run].status, expected, "\(outcomes)")
    }
  }

  func testTheStatusOfAnUnfinishedRunTellsWhatItIsDoing() throws {
    var runner = FakeJobRunner()
    let other = try runner.start(Fixture.job(["id": "other", "resources": ["port"]]))
    let run = try runner.start(
      Fixture.job(steps: [
        Fixture.command("a"), Fixture.command("b"),
        Fixture.command("c", ["dependsOn": ["a"], "resources": ["port"]]),
        Fixture.command("d", ["dependsOn": ["b"]]),
      ]))
    try runner.operate(run) { try $0.hold("d") }
    XCTAssertEqual(runner[run].status, .running)

    try runner.operate(run) { $0.setWaitingInput(true, "a") }
    XCTAssertEqual(runner[run].status, .waitingInput, "ほかのステップが動いていても、確認待ちを伝える")
    try runner.operate(run) { $0.setWaitingInput(false, "a") }
    XCTAssertEqual(runner[run].status, .running)

    runner.finish(run, "a")
    runner.finish(run, "b")
    XCTAssertEqual(
      runner.statuses(run), ["a": .succeeded, "b": .succeeded, "c": .queued, "d": .held])
    XCTAssertEqual(runner[run].status, .running, "空きを待つステップがあれば、保留で止まってはいない")

    runner.finish(other, "a")
    runner.finish(run, "c")
    XCTAssertEqual(runner[run].status, .held)
  }
}
