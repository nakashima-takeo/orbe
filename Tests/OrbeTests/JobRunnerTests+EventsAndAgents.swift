import Darwin
import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// できごとによる起動と、AI のステップの組み合わせ。
///
/// 壊れると何が起きるか: AI が加えた変更で、ジョブがもう一度起動する。AI の作業に続くジョブが動かないか、2 度動く。Orbe を終了した後に、AI か
/// 監視コマンドの片方だけが動き続ける。
extension JobRunnerTests {
  private typealias Support = HarnessEngineTestSupport

  func testAnEventPayloadReachesThePromptOfAnAgent() throws {
    try Support.stageBundledOrbeMcp()
    openRunner()
    try register(
      "job", ["triggers": [Self.event()]],
      steps: [Self.agent("a", "!say {{trigger.payload.branch}}")])

    guard case .accepted(let run) = try emit(.object(["branch": .string("fix")]))["job"] else {
      return XCTFail("起動していない")
    }

    XCTAssertEqual(try ended(run).result("a")?.output, "fix")
  }

  /// 答えを待つ時間は長くなるので、その間は監視コマンドを動かさず、実行が終わった後に、実行の間の変化を 1 回だけ見送る。
  func testTheCommandDoesNotRunWhileAnAgentWaitsForAnAnswer() throws {
    try Support.stageBundledOrbeMcp()
    var now = Self.at("08:00")
    openRunner { now }
    try write("1")
    try register(
      "job", ["triggers": [watch()]], steps: [Self.agent("a", "!permission deploy")])
    check()
    now += 60
    try write("2")
    check()
    let hub = try conversation()
    let run = try XCTUnwrap(runs(of: "job").first?.id)
    awaitStatus(.waitingInput, run)
    XCTAssertEqual(
      try runner.eventStates(of: Self.watched.job)["w"]?.lastCheck?.isFollowedByRun, true)

    now += 24 * 3600
    try write("3")
    runner.tick()
    XCTAssertTrue(runner.checks.isEmpty)
    try allow(hub)

    XCTAssertEqual(try ended(run).status, .succeeded)
    check()
    XCTAssertEqual(try runs(of: "job").map(\.status), [.succeeded, .skipped])
  }

  func testTheEndOfAnAgentStartsTheNextJobOnce() throws {
    try Support.stageBundledOrbeMcp()
    openRunner()
    try register("build", steps: [Self.shell("a", "true")])
    try register(
      "next", ["triggers": [Self.completion("build", ["on": "any"])]],
      steps: [Self.shell("a", "true")])
    var expected: [JSONValue] = []
    for status in [JobRunStatus.succeeded, .failed, .cancelled] {
      let last = status == .failed ? "!stop refusal" : "!say x"
      try register("build", steps: [Self.agent("a", "!permission deploy\n\(last)")])
      let run = try start("build")
      awaitStatus(.waitingInput, run)

      if status == .cancelled { try runner.cancel(run) } else { try allow(conversation()) }

      let ended = try ended(run)
      XCTAssertEqual(ended.status, status)
      if status != .cancelled { expected.append(ended.completionPayload) }
      XCTAssertEqual(
        try settledRuns(of: "next").map(\.inputs.payload), expected, "\(status) の後")
    }
  }

  /// コマンド・AI・監視コマンド・作業場の作成を始める。`name` は、ほかと重ならない名前。
  private func startEverything(_ name: String) throws -> (runs: [UUID], processes: [pid_t]) {
    let command = { [self] (kind: String) in
      "\(record("$$", in: "\(name)-\(kind)")); sleep 60"
    }
    try register(
      "watching", ["triggers": [watch(["shell": command("watch")])]],
      steps: [Self.shell("a", "true")])
    try register("command", steps: [Self.shell("a", command("step"))])
    try register("agent", steps: [Self.agent("a", "!hang")])
    try register("worktree", Self.location(), steps: [Self.shell("a", "true")])
    let agentRun = try start("agent")
    let runs = [agentRun, try start("command"), try start("worktree")]
    let agent = try XCTUnwrap(conversation().rootSession.connection).process.pid
    let commands = try ["watch", "step"].map {
      awaitFile("\(name)-\($0)")
      return try pid(in: "\(name)-\($0)")
    }
    return (runs, commands + [agent])
  }

  /// 止め方ごとに、コマンド・AI・監視コマンド・作業場の作成がすべて止まり、次に開いたときに、終わっていない扱いの記録が残らない。
  func testEverythingBeingRunIsStoppedTogether() throws {
    try Support.stageBundledOrbeMcp()
    let fixture = try GitHangFixture()
    try fixture.installHook("post-checkout", body: fixture.waitingBody)
    folders[Self.workspace] = fixture.root
    let ways: [(String, () throws -> Void)] = [
      (
        "quit",
        { [self] in
          let stopped = try XCTUnwrap(runner.beginShutdown())
          Support.awaitMainVoid { await stopped.value }
          XCTAssertTrue(runner.isIdle, "止まり切る前に、終了を先へ進めた")
        }
      ),
      ("abandon", { [self] in runner.abandon("broken") }),
      ("remove", { [self] in runner.removeWorkspace(Self.workspace) }),
      (
        "crash",
        { [self] in
          try crash()
          // 作成の順番待ちの列はこのプロセスに残るので、番を持つ git を終わらせる。
          fixture.release()
        }
      ),
    ]
    for (name, act) in ways {
      openRunner()
      let (runs, processes) = try startEverything(name)
      XCTAssertTrue(fixture.pumpUntilHung())

      try act()

      if name != "crash" {
        pumpMain(until: { runner.isIdle }, timeout: 20, "\(name): 止まらない")
        XCTAssertNil(activity, "\(name): 止まった後も、App Nap を止めている")
        runner.close()
      }
      openRunner()
      for pid in processes { assertGone(pid) }
      XCTAssertEqual(try runner.store.openChecks(), [], name)
      XCTAssertEqual(try runner.store.openAttempts(), [], name)
      for run in runs {
        XCTAssertEqual(
          try runner.store.run(run)?.status, name == "remove" ? nil : .cancelled, name)
      }
      pumpMain(
        until: { (try? runner.store.unsettledWorktrees().isEmpty) == true }, timeout: 20,
        "\(name): 作業場が残っている")
      assertOnlyMain(in: fixture.root)
      pumpMain(
        until: { !harness.hubRegistry.hasAnyLiveEntries }, timeout: 20, "\(name): 会話が残っている")
      runner.removeWorkspace(Self.workspace)
      runner.closeAndStop()
      try FileManager.default.removeItem(atPath: fixture.started)
    }
  }
}
