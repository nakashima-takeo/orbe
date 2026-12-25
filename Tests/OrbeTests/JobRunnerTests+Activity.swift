import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 隠れていて使われていない Orbe の動きを macOS が抑えるのを、止めている間。
///
/// 壊れると何が起きるか: 止めなければ、予定の起動とステップの進みが十数秒遅れる。終わった後も止めたままだと、使っていない Orbe が電力を
/// 使い続ける。
extension JobRunnerTests {
  func testOrbeIsNotSlowedWhileACommandRuns() throws {
    openRunner(isTimed: true)
    let gate = try CommandGate()
    let script = "touch '\(path("started"))'; \(gate.wait); exit 1"
    try register(
      "job", steps: [Self.shell("a", script, ["retry": ["count": 1, "delaySeconds": 30]])])
    XCTAssertNil(activity, "何も動いていない")

    let id = try start("job")
    awaitFile("started")
    XCTAssertNotNil(activity)
    try gate.open()
    pumpMain(until: { activity == nil }, "再試行までの間も、止めたまま")
    XCTAssertEqual(runner.runs[id]?.status, .running, "前提: 再試行を待っている")
    try pass(30, "再試行までの間")
    XCTAssertNotNil(activity)

    XCTAssertEqual(try ended(id).status, .failed)
    XCTAssertNil(activity)
  }

  /// ジョブを使えなくなった後も、動いているコマンドを止め切るまでは、App Nap を止め続ける。
  func testOrbeIsNotSlowedUntilEveryCommandHasStopped() throws {
    let endings: [(String, () -> Void)] = [
      ("quit", { [self] in _ = runner.beginShutdown() }),
      ("abandon", { [self] in runner.abandon("broken") }),
    ]
    for (name, end) in endings {
      openRunner(isTimed: true)
      try register("job", steps: [Self.shell("a", "\(stubbornSleep(pidIn: name)); wait")])
      _ = try start("job")
      for file in [name, name + ".ready"] { awaitFile(file) }

      end()

      XCTAssertNotNil(activity, "\(name): コマンドが止まり切っていない")
      XCTAssertFalse(runner.isIdle, "\(name): 前提")
      try pass(JobCommand.grace.kill, "\(name): SIGKILL までの時間")
      pumpMain(until: { runner.isIdle }, "\(name): コマンドが止まらない")
      XCTAssertNil(activity, name)
      runner.close()
    }
  }

  /// 作業場を作るのは、ステップを始めるため。片付けを待っているものは無い。
  func testOrbeIsNotSlowedWhileAWorktreeIsMade() throws {
    let fixture = try openHangingRepository(isTimed: true)
    let common = try XCTUnwrap(try gitResult { GitRepo.open(cwd: fixture.root, completion: $0) })
      .commonDir
    let gate = try CommandGate()
    try register("job", Self.location(), steps: [Self.shell("a", gate.wait)])
    let id = try start("job")
    XCTAssertNotNil(activity)
    XCTAssertTrue(fixture.pumpUntilHung())
    XCTAssertNotNil(activity, "作っている途中")

    try blockSaving()
    fixture.release()
    pumpMain(until: { runner.isUnsaved }, timeout: 20)
    XCTAssertNil(activity, "作り終えて、保存できるのを待っている")
    try unblockSaving()
    clock.advance(by: JobRunner.saveRetryInterval)
    XCTAssertNotNil(activity, "ステップが動いている")

    var leave: (() -> Void)?
    GitWorktreeQueue.enter(common, handle: .init()) { leave = $0 }
    try gate.open()
    XCTAssertEqual(try ended(id).status, .succeeded)
    XCTAssertEqual(try worktree(of: id).state, .ready, "前提: 片付けが残っている")
    XCTAssertNil(activity, "片付けている")
    leave?()
    XCTAssertEqual(try settledWorktree(of: id).state, .removed)
  }

  func testOrbeIsNotSlowedUntilAHalfMadeWorktreeIsRemoved() throws {
    let fixture = try openHangingRepository()
    try register("job", Self.location(), steps: [Self.shell("a", "true")])
    _ = try start("job")
    XCTAssertTrue(fixture.pumpUntilHung())

    runner.abandon("broken")

    XCTAssertNotNil(activity, "作りかけが残っている")
    XCTAssertFalse(runner.isIdle, "前提")
    pumpMain(until: { runner.isIdle }, timeout: 20)
    XCTAssertNil(activity)
    assertOnlyMain(in: fixture.root)
  }

  /// 同じ会話を使うために順番を待つステップも、進んでいない。
  func testOrbeIsSlowedWhileAgentsWaitForAnAnswer() throws {
    try HarnessEngineTestSupport.stageBundledOrbeMcp()
    openRunner()
    let continuing: JobFields = ["continueFrom": "a", "dependsOn": ["a"]]
    try register(
      "job",
      steps: [
        Self.agent("a", "!say 1"), Self.agent("b", "!permission deploy", continuing),
        Self.agent("c", "!say 2", continuing),
      ])

    let id = try start("job")
    XCTAssertNotNil(activity)
    awaitStatus(.waitingInput, id)
    XCTAssertNil(activity)
    let hub = try conversation()
    try hub.answer(
      inquiryId: XCTUnwrap(hub.currentInquiry).id, with: .permission(optionId: "allow"))
    awaitStatus(.running, id)
    XCTAssertNotNil(activity)

    XCTAssertEqual(try ended(id).status, .succeeded)
    XCTAssertNil(activity)
  }

  func testOrbeIsNotSlowedAroundAPlannedTime() throws {
    var now = Self.at("09:00") - 24 * 60 * 60
    openRunner { now }
    /// `time` になったときに、止めているか。
    func isActive(at time: Date) -> Bool {
      now = time
      runner.tick()
      return activity != nil
    }
    for time in [now, Self.at("09:00") - 60] { XCTAssertFalse(isActive(at: time), "予定が無い") }

    now = Self.at("08:00")
    try register("job", ["triggers": [Self.hourly()]], steps: [Self.shell("a", "true")])
    XCTAssertFalse(isActive(at: Self.at("09:00") - 121))
    XCTAssertTrue(isActive(at: Self.at("09:00") - 120))
    _ = isActive(at: Self.at("09:00"))
    XCTAssertEqual(try settledHistory("job"), ["hourly 09:00Z succeeded"])
    XCTAssertNil(activity, "起動した後")

    try blockSaving()
    XCTAssertTrue(isActive(at: Self.at("10:00") + 59), "保存できず、起動していない")
    XCTAssertFalse(isActive(at: Self.at("10:00") + 60), "定刻とみなす時間を過ぎた")
    try unblockSaving()
    _ = isActive(at: Self.at("10:30"))
    _ = try settledHistory("job")

    XCTAssertTrue(isActive(at: Self.at("11:00") - 60))
    _ = runner.beginShutdown()
    XCTAssertNil(activity, "終了を始めた後は起動しない")
    runner.close()

    openRunner { now }
    pumpMain(until: { activity != nil }, "Orbe を起動した時点で、予定の時刻が近い")
    runner.abandon("broken")
    XCTAssertNil(activity, "ジョブを使えなくなった後は起動しない")
  }

  /// 予定の前に、ほかに何も起きなくても、備え始める。
  func testOrbePreparesForAPlannedTimeWithoutAnyOtherEvent() throws {
    let stopped = Self.at("09:00") - 121
    var resumedAt: Date?
    openRunner { resumedAt.map { stopped + Date().timeIntervalSince($0) } ?? stopped }
    try register("job", ["triggers": [Self.hourly()]], steps: [Self.shell("a", "true")])
    XCTAssertNil(activity)

    resumedAt = Date()

    pumpMain(until: { activity != nil }, "予定の前に備えない")
  }
}
