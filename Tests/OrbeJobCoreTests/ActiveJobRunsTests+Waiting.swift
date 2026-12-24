import OrbeJobCore
import XCTest

/// 待つ時間の上限——始まらないまま過ぎたものを、理由を付けて失敗にする。
extension ActiveJobRunsTests {
  /// `port` を確保したまま動くジョブ。
  static let port = Fixture.job(["id": "port", "resources": ["port"]])

  /// 順番を待ち、続けてリソースを待つ間も、通して数える。
  func testARunThatWaitsPastItsLimitFails() throws {
    var runner = FakeJobRunner()
    let nightly = Fixture.job([
      "concurrency": ["kind": "queue"], "resources": ["port"], "waitTimeoutSeconds": 60,
    ])
    let first = try runner.start(nightly)
    let port = try runner.start(Self.port)
    let second = try runner.start(nightly)
    XCTAssertEqual(runner.cause(second), .previousRun)
    runner.wait(40)
    runner.finish(first, "a")
    XCTAssertEqual(runner.cause(second), .resources(["port"]))
    XCTAssertEqual(runner.secondsToDeadline, 20)
    runner.wait(19)
    XCTAssertEqual(runner[second].status, .queued)
    runner.wait(1)
    XCTAssertEqual(runner[second].status, .failed, "スキップでは、既定の通知で気づけない")
    let reason = try XCTUnwrap(runner[second].reason)
    XCTAssertTrue(reason.contains("port"), reason)

    try runner.operate(second) { try $0.rerun() }
    XCTAssertEqual(runner.secondsToDeadline, 60, "やり直したら、数え直す")
    runner.finish(port, "a")
    XCTAssertEqual(runner[second].status, .running)
  }

  func testAStepThatWaitsPastItsLimitFailsAndItsFollowersGoOn() throws {
    var runner = FakeJobRunner()
    _ = try runner.start(Self.port)
    let run = try runner.start(
      Fixture.job(
        ["waitTimeoutSeconds": 60],
        steps: [
          Fixture.command("deploy", ["resources": ["port"]]),
          Fixture.command("report", ["dependsOn": ["deploy"], "on": "failed"]),
        ]))
    runner.wait(60)
    XCTAssertEqual(runner.statuses(run), ["deploy": .failed, "report": .running])
    let reason = try XCTUnwrap(runner[run].steps["deploy"]?.reason)
    XCTAssertTrue(reason.contains("port"), reason)
  }

  /// 1 つずつ後続へ進めると、`b` がまだ失敗していないうちに `fix` の条件を評価する。
  func testStepsThatFailAtTheSameLimitAreAllSeenByWhatFollows() throws {
    let waiting: Fields = ["resources": ["port"]]
    let fix = Fixture.command(
      "fix",
      [
        "dependsOn": ["a", "b"], "join": "any", "on": "failed",
        "when": "steps.b.status == 'failed'",
      ])
    for ids in [["a", "b"], ["b", "a"]] {
      var runner = FakeJobRunner()
      _ = try runner.start(Self.port)
      let steps = try runner.start(
        Fixture.job(
          ["waitTimeoutSeconds": 60], steps: ids.map { Fixture.command($0, waiting) } + [fix]))
      let calls = try runner.start(
        Fixture.job(["id": "calls"], steps: ids.map { Fixture.subjob($0, "inner") } + [fix]))
      for caller in runner.started {
        _ = try runner.call(
          Fixture.job(waiting.merging(["id": "inner", "waitTimeoutSeconds": 60]) { $1 }),
          from: caller)
      }
      runner.wait(60)
      for run in [steps, calls] {
        XCTAssertEqual(
          runner.statuses(run), ["a": .failed, "b": .failed, "fix": .running], "\(ids)")
      }
    }
  }

  /// 遅くなりすぎたら動かさずに知らせるための上限なので、始められるようになっていても始めない。スリープからの復帰と、Orbe の終了を
  /// またいだ後に起きる。
  func testWhatPassedItsLimitFailsEvenWhenItCanStart() throws {
    var active = ActiveJobRuns()
    let now = Fixture.date("2026-06-19 09:00")
    let needsPort: Fields = ["resources": ["port"]]
    let port = try Fixture.run(Self.port)
    let lateRun = try Fixture.run(
      Fixture.job(needsPort.merging(["id": "run", "waitTimeoutSeconds": 60]) { $1 }))
    let lateStep = try Fixture.run(
      Fixture.job(
        ["id": "step", "waitTimeoutSeconds": 60], steps: [Fixture.command("a", needsPort)]))
    let patient = try Fixture.run(Fixture.job(needsPort.merging(["id": "patient"]) { $1 }))
    for run in [port, lateRun, lateStep, patient] { XCTAssertTrue(active.submit(run)) }
    _ = active.startReady(capacities: [:], now: now)
    active.update(port.id) { $0.finish("a", .init(status: .succeeded)) }

    let started = active.startReady(capacities: [:], now: now + 3600)

    XCTAssertEqual(started, [StepAddress(run: patient.id, step: "a")], "上限の無い実行は、待っていた時間によらず始まる")
    let failed = active.takeEnded().filter { $0.status == .failed }
    XCTAssertEqual(Set(failed.map(\.id)), [lateRun.id, lateStep.id])
  }

  /// ステップを保留していても、順番を待つ時間は数える。保留が無くても待つため。
  func testARunWaitingForItsTurnFailsAtItsLimitEvenWithAHeldStep() throws {
    var runner = FakeJobRunner()
    let nightly = Fixture.job(["concurrency": ["kind": "queue"], "waitTimeoutSeconds": 60])
    _ = try runner.start(nightly)
    let second = try runner.start(nightly)
    runner.wait(50)
    try runner.operate(second) { try $0.hold("a") }
    XCTAssertEqual(runner.secondsToDeadline, 10)
    runner.wait(10)
    XCTAssertEqual(runner[second].status, .failed)
  }

  /// 人が止めていた時間で、失敗にしない。
  func testTheTimeAStepIsHeldDoesNotCount() throws {
    var runner = FakeJobRunner()
    _ = try runner.start(Self.port)
    let run = try runner.start(
      Fixture.job(
        ["waitTimeoutSeconds": 60], steps: [Fixture.command("a", ["resources": ["port"]])]))
    runner.wait(50)
    try runner.operate(run) { try $0.hold("a") }
    XCTAssertNil(runner.secondsToDeadline)
    runner.wait(3600)
    XCTAssertEqual(runner.statuses(run), ["a": .held])
    try runner.operate(run) { try $0.release("a") }
    XCTAssertEqual(runner.secondsToDeadline, 60)
  }
}
