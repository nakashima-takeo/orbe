import OrbeJobCore
import XCTest

/// 終わっていない実行の全体——多重起動・リソース・待つ時間の上限・`subjob` の連動から、今始めるものを決める。
///
/// 壊れると何が起きるか。同じジョブが重なって動き、同じファイルやシミュレータを奪い合う。実行が互いを待って止まり、
/// 以後の回も起動しない。待ち続けていることに、誰も気づけない。
final class ActiveJobRunsTests: XCTestCase {
  private func job(_ concurrency: Fields) -> Fields { Fixture.job(["concurrency": concurrency]) }

  // MARK: 多重起動

  /// 確認待ち・保留・リソース待ち・中断の途中の実行も、終わっていない。
  func testSkipRefusesARunUntilThePreviousOneEnds() throws {
    var runner = FakeJobRunner()
    let other = try runner.start(Fixture.job(["id": "other", "resources": ["port"]]))
    let nightly = Fixture.job(steps: [
      Fixture.command("a"), Fixture.command("b", ["dependsOn": ["a"], "resources": ["port"]]),
    ])
    let first = try runner.start(nightly)
    let next = try Fixture.run(nightly)
    let events: [(JobRunStatus, (inout FakeJobRunner) throws -> Void)] = [
      (.running, { _ in }),
      (.waitingInput, { try $0.operate(first) { $0.setWaitingInput(true, "a") } }),
      (
        .held,
        {
          try $0.operate(first) { try $0.hold("b") }
          $0.finish(first, "a")
        }
      ),
      (.running, { try $0.operate(first) { try $0.release("b") } }),
      (
        .running,
        {
          $0.finish(other, "a")
          try $0.operate(first) { try $0.cancel() }
        }
      ),
    ]
    for (index, (status, event)) in events.enumerated() {
      try event(&runner)
      XCTAssertEqual(runner[first].status, status, "\(index)")
      XCTAssertFalse(runner.submit(next), "\(index)")
    }
    runner.finish(first, "b", .failed)
    XCTAssertTrue(runner.submit(next))
  }

  func testADismissedRunIsSkippedNotSucceeded() throws {
    var run = try Fixture.run(Fixture.job())
    run.dismiss(reason: "the previous run has not ended")
    XCTAssertTrue(run.isEnded)
    XCTAssertEqual(run.status, .skipped)
  }

  func testTheSameIDInAnotherWorkspaceIsAnotherJob() throws {
    var runner = FakeJobRunner()
    _ = try runner.start(Fixture.job())
    let there = try Fixture.run(Fixture.job(), in: UUID())
    XCTAssertTrue(runner.submit(there))
    XCTAssertEqual(runner[there.id].status, .running)
  }

  func testQueueAndParallelStartRunsInOrderUpToTheirLimit() throws {
    let cases: [(Fields, Int)] = [(["kind": "queue"], 1), (["kind": "parallel", "limit": 2], 2)]
    for (concurrency, limit) in cases {
      var runner = FakeJobRunner()
      let runs = try (0..<4).map { _ in try runner.start(job(concurrency)) }
      for ended in 0..<runs.count {
        XCTAssertEqual(
          runs.map { runner[$0].status },
          runs.indices.map {
            $0 < ended ? .succeeded : $0 < ended + limit ? .running : .queued
          }, "\(concurrency) \(ended)")
        runner.finish(runs[ended], "a")
      }
    }
  }

  /// 順番を待っている間に定義が変わり、上限の違う実行が並ぶことがある。
  func testARunWithAHigherLimitDoesNotOvertakeTheSameJob() throws {
    var runner = FakeJobRunner()
    let first = try runner.start(job(["kind": "queue"]))
    let second = try runner.start(job(["kind": "queue"]))
    let third = try runner.start(job(["kind": "parallel", "limit": 2]))
    XCTAssertEqual(runner.cause(second), .previousRun)
    XCTAssertEqual(runner.cause(third), .previousRun)
    runner.finish(first, "a")
    XCTAssertEqual([second, third].map { runner[$0].status }, [.running, .running])
  }

  func testCancelPreviousStartsAfterEveryPreviousRunStops() throws {
    var runner = FakeJobRunner()
    let runs = try (0..<3).map { _ in try runner.start(job(["kind": "cancelPrevious"])) }
    XCTAssertEqual(runs.map { runner[$0].status }, [.running, .cancelled, .queued])
    XCTAssertEqual(runner.active.stepsToStop, [StepAddress(run: runs[0], step: "a")])
    runner.finish(runs[0], "a", .failed)
    XCTAssertEqual(runs.map { runner[$0].status }, [.cancelled, .cancelled, .running])
  }

  /// 「すべて補完」の回は、続く「すべて補完」の回に中断されず、見送られもせずに、受け付けた順に 1 つずつ動く。
  func testAnAutomaticStartThatWaitsRunsAfterThePreviousRunWhateverTheConcurrency() throws {
    for kind in ["skip", "cancelPrevious"] {
      var runner = FakeJobRunner()
      let runs = try (0..<3).map { _ in try Fixture.run(job(["kind": kind])) }
      for run in runs { runner.submitAutomatically(run, waitsForPreviousRun: true) }
      XCTAssertEqual(runs.map { runner[$0.id].status }, [.running, .queued, .queued], kind)
      runner.finish(runs[0].id, "a")
      XCTAssertEqual(runs.map { runner[$0.id].status }, [.succeeded, .running, .queued], kind)
    }
  }

  /// 終わったときに、順番を手放している。
  func testRerunningAnEndedRunIsSubjectToConcurrencyAgain() throws {
    var runner = FakeJobRunner()
    let first = try runner.start(Fixture.job())
    runner.finish(first, "a", .failed)
    let second = try runner.start(Fixture.job())
    var rerun = runner[first]
    try rerun.rerun()
    XCTAssertFalse(runner.submit(rerun))
    runner.finish(second, "a")
    XCTAssertTrue(runner.submit(rerun))
    XCTAssertEqual(runner[first].status, .running)
  }

  // MARK: まとめて適用した操作

  /// 前の操作だけが残ると、拒否したのに、実行が進んだり終わったりする。
  func testARefusedOperationUndoesTheOnesBeforeItInTheSameUpdate() throws {
    var runner = FakeJobRunner()
    let running = try runner.start(Fixture.job(["resources": ["port"]]))
    let waiting = try runner.start(Fixture.job(["id": "waiting", "resources": ["port"]]))
    assertRefused(runner.active) {
      try $0.update(running) {
        try $0.cancel()
        try $0.hold("a")
      }
    }
    assertRefused(runner.active, "始まる前の実行は、中断した時点で終わる") {
      try $0.update(waiting) {
        try $0.cancel()
        try $0.hold("a")
      }
    }
  }

  // MARK: リソース

  /// 空いた分から 1 つずつ確保すると、逆の順に確保する実行と、互いを待って止まる。
  func testARunTakesAllItsResourcesTogetherAndIsOvertakenUntilThen() throws {
    var runner = FakeJobRunner()
    func holding(_ id: String, _ resources: [String]) -> Fields {
      Fixture.job(["id": id, "resources": resources])
    }
    let port = try runner.start(holding("port", ["port"]))
    let both = try runner.start(holding("both", ["sim", "port"]))
    let sim = try runner.start(holding("sim", ["sim"]))
    let reversed = try runner.start(holding("reversed", ["port", "sim"]))
    let runs = [port, both, sim, reversed]
    XCTAssertEqual(runs.map { runner[$0].status }, [.running, .queued, .running, .queued])

    runner.finish(port, "a")
    XCTAssertEqual(runner.cause(both), .resources(["sim"]))
    XCTAssertEqual(runner.cause(reversed), .resources(["sim"]))
    runner.finish(sim, "a")
    XCTAssertEqual([both, reversed].map { runner[$0].status }, [.running, .queued])
    runner.finish(both, "a")
    XCTAssertEqual(runner[reversed].status, .running)
  }

  func testAJobHoldsItsResourcesUntilItEndsAndAStepWhileItRuns() throws {
    let port: Fields = ["resources": ["port"]]
    for isOfJob in [true, false] {
      var runner = FakeJobRunner()
      let run = try runner.start(
        Fixture.job(
          isOfJob ? port : [:],
          steps: [
            Fixture.command("a", isOfJob ? [:] : port), Fixture.command("b", ["dependsOn": ["a"]]),
          ]))
      let other = try runner.start(Fixture.job(["id": "other", "resources": ["port"]]))
      try runner.operate(run) { $0.setWaitingInput(true, "a") }
      XCTAssertEqual(runner[other].status, .queued, "確認待ちの間も手放さない")
      runner.finish(run, "a")
      XCTAssertEqual(runner[other].status, isOfJob ? .queued : .running)
      runner.finish(run, "b")
      XCTAssertEqual(runner[other].status, .running)
    }
  }

  /// 中のステップを全体の容量で数えると、自分が確保した分を待って止まるか、ほかの実行の分まで使う。
  func testStepsShareTheSingleResourceTheirJobHolds() throws {
    var runner = FakeJobRunner(capacities: ["sim": 2])
    let run = try runner.start(
      Fixture.job(
        ["resources": ["sim"]],
        steps: ["a", "b"].map { Fixture.command($0, ["resources": ["sim"]]) }))
    let others = try ["second", "third"].map {
      try runner.start(Fixture.job(["id": $0, "resources": ["sim"]]))
    }
    XCTAssertEqual(runner.statuses(run), ["a": .running, "b": .queued])
    XCTAssertEqual(others.map { runner[$0].status }, [.running, .queued])
    runner.finish(run, "a")
    XCTAssertEqual(runner.started, [StepAddress(run: run, step: "b")])
  }
}
