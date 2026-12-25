import Foundation
import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `orb job` で、ジョブを起動し、終わりを待ち、止まった所を読んで続きを進められること。制御 API を通して、製品の `JobRunner` を操作する。
///
/// 壊れると何が起きるか: 失敗したジョブを待っていたスクリプトが、成功とみなして次へ進む。`orb` と制御 API の間で名前が食い違い、止めたい
/// 実行を止められない。長い出力を読もうとすると、接続が切れて何も読めない。
extension JobRunnerTests {
  func serveControl() {
    let target = FakeControlTarget()
    let server = ControlServer.shared
    server.start(target: target)
    server.queue.sync {}
    server.jobs = runner
    addTeardownBlock {
      // `ControlServer` は `target` を弱参照で持つ。
      withExtendedLifetime(target) { MainActor.assumeIsolated { server.stop() } }
    }
  }

  /// `orb job` を実行し、終了コードが `status` であることを確かめる。
  @discardableResult
  private func orb(
    _ args: [String], status: Int32 = 0, file: StaticString = #filePath, line: UInt = #line
  ) -> ControlProcess.Outcome {
    let outcome = ControlProcess.run(
      ControlProcess.executable("orbe-cli"), ["job"] + args,
      env: ControlProcess.childEnv(["ORBE_JOB_WORKSPACE": Self.workspace.uuidString]),
      file: file, line: line)
    XCTAssertEqual(
      outcome.status, status, "\(args): \(outcome.stdout)\(outcome.stderr)", file: file, line: line)
    return outcome
  }

  private func rows(_ text: String) -> [[String]] {
    text.split(separator: "\n").map { $0.split(separator: "\t").map(String.init) }
  }

  /// コマンドの中の `orb` は、ジョブを動かしている Orbe につながる。
  ///
  /// 保存先を指定していない Orbe と同じ条件にするため、テストの環境が持つ `ORBE_STATE_DIR` を外す。接続先が渡らないと、利用者が使っている
  /// Orbe につながるので、`orb` を実行する前に確かめる。
  func testOrbInACommandReachesTheOrbeThatRunsTheJob() throws {
    try ControlProcess.stageBundle()
    openRunner()
    serveControl()
    let script = """
      [ "$ORBE_SOCK" = '\(ControlServer.shared.socketPath)' ] || exit 9
      unset ORBE_STATE_DIR
      orb job list
      """
    try register("job", steps: [Self.shell("a", script)])

    let result = try XCTUnwrap(ended(start("job")).steps["a"]?.state.result)

    XCTAssertEqual(result.exitCode, 0, "\(result)")
    XCTAssertEqual(rows(result.output ?? "").map { $0[1] }, ["job"])
  }

  // MARK: - 起動・完了待ち・参照

  /// 時間切れでは、途中の状態を、終わり方として標準出力に出さない。
  func testTheExitCodeOfWaitTellsHowTheRunEnded() throws {
    openRunner()
    serveControl()
    let gate = try CommandGate()
    try register("passing", steps: [Self.shell("a", gate.wait)])
    try register("failing", steps: [Self.shell("a", "exit 5")])

    let passing = try start("passing")
    let wait = ["wait", passing.uuidString]
    XCTAssertEqual(orb(wait + ["--timeout-ms", "50"], status: 124).stdout, "")
    runner.advance { $0.update(passing) { $0.setWaitingInput(true, "a") } }
    orb(wait, status: 3)
    runner.advance { $0.update(passing) { $0.setWaitingInput(false, "a") } }
    try gate.open()
    orb(wait, status: 0)

    let failing = try start("failing")
    let shown = orb(["wait", failing.uuidString], status: 4).stdout
    let reason = try XCTUnwrap(ended(failing).steps["a"]?.reason)
    XCTAssertEqual(shown, "failed\ta: \(reason)\n")
  }

  func testAFailedRunCanBeReadAndResumed() throws {
    openRunner()
    serveControl()
    try register(
      "job", ["params": ["n": ["type": "number"]]],
      steps: [
        Self.shell(
          "a", "echo \"n=$N\"; test -e '\(path("fixed"))'", ["env": ["N": "{{params.n}}"]]),
        Self.shell("b", "true", ["dependsOn": ["a"]]),
      ])

    let run = orb(["run", "job", "--param", "n=5"]).stdout.trimmingCharacters(in: .newlines)
    orb(["wait", run], status: 4)
    let listed = rows(orb(["runs", "job"]).stdout).map { Array($0.prefix(4)) }
    XCTAssertEqual(listed, [[run, Self.workspace.uuidString, "job", "failed"]])
    let shown = orb(["show", run]).stdout
    XCTAssertTrue(shown.contains("\nparams: {\"n\":5}\n"), shown)
    XCTAssertTrue(shown.contains("\na\tfailed\t-\t1\t"), shown)
    XCTAssertTrue(orb(["log", run]).stdout.contains("\nn=5\n"))

    XCTAssertEqual(
      orb(["force-succeed", run, "--step", "a"]).stdout, "ok: force-succeed \(run) a (reset: b)\n")
    orb(["wait", run])

    XCTAssertTrue(FileManager.default.createFile(atPath: path("fixed"), contents: nil))
    XCTAssertEqual(orb(["rerun", run, "--step", "a"]).stdout, "ok: rerun \(run) (reset: a, b)\n")
    orb(["wait", run])
    let second = orb(["log", run, "--step", "a", "--attempt", "2"]).stdout
    XCTAssertTrue(second.hasPrefix("== a\t2\tsucceeded\t0\t"), second)
  }

  func testALargePayloadIsShownOnlyOnRequest() throws {
    openRunner()
    serveControl()
    try register("job", ["triggers": [Self.event()]], steps: [Self.shell("a", "true")])
    func payload(_ bytes: Int) -> JSONValue { .string(String(repeating: "x", count: bytes - 2)) }
    func startWithPayload(_ bytes: Int) throws -> UUID {
      _ = try emit(payload(bytes))
      return try XCTUnwrap(runs(of: "job").last).id
    }

    try checkOmission(
      "payload", text: { payload($0).compactText }, start: startWithPayload)
  }

  func testLargeParamsAreShownOnlyOnRequest() throws {
    openRunner()
    serveControl()
    try register("job", ["params": ["text": JobFields()]], steps: [Self.shell("a", "true")])
    func params(_ bytes: Int) -> [String: JSONValue] {
      ["text": .string(String(repeating: "x", count: bytes - #"{"text":""}"#.utf8.count))]
    }

    try checkOmission(
      "params", text: { JSONValue.object(params($0)).compactText },
      start: { try start("job", params($0)) })
  }

  private func checkOmission(
    _ name: String, text: (Int) -> String, start: (Int) throws -> UUID
  ) throws {
    let limit = JobLimits.shownValueBytes
    func show(_ run: UUID, _ options: [String] = []) throws -> ControlProcess.Outcome {
      XCTAssertEqual(try ended(run).status, .succeeded)
      return orb(["show", run.uuidString] + options)
    }

    let fitting = try show(start(limit))
    XCTAssertTrue(
      fitting.stdout.contains("\n\(name): \(text(limit))\n\(name)Bytes: \(limit)\n"), name)
    XCTAssertEqual(fitting.stderr, "")

    let large = try start(limit + 1)
    let omitted = try show(large)
    XCTAssertFalse(omitted.stdout.contains("\n\(name): "), name)
    XCTAssertTrue(omitted.stdout.contains("\n\(name)Bytes: \(limit + 1)\n"), omitted.stdout)
    XCTAssertEqual(omitted.stderr, "\(name) omitted (pass --full)\n")

    let whole = try show(large, ["--full"])
    XCTAssertTrue(whole.stdout.contains("\n\(name): \(text(limit + 1))\n"), name)
    XCTAssertEqual(whole.stderr, "")
  }

  /// 読み戻せない深さの付帯情報を受け付けると、起動した実行を開けない。
  func testAPayloadNestedToTheLimitCanBeReadBack() throws {
    openRunner()
    serveControl()
    try register("job", ["triggers": [Self.event()]], steps: [Self.shell("a", "true")])
    let payload = String(repeating: "[", count: 64) + String(repeating: "]", count: 64)
    let run = rows(orb(["emit", "pushed", "--payload", payload]).stdout)[0][3]
    XCTAssertEqual(try ended(XCTUnwrap(UUID(uuidString: run))).status, .succeeded)
    XCTAssertTrue(orb(["show", run]).stdout.contains("\npayload: \(payload)\n"))

    let refused = orb(["emit", "pushed", "--payload", "[\(payload)]"], status: 2)
    XCTAssertTrue(refused.stderr.contains("nested more than 64 levels"), refused.stderr)
  }

  /// 起動を繰り返して止まったきっかけ `e` を持つ、`job` を登録する。
  private func registerWithAStoppedTrigger() throws {
    try register(
      "job", ["triggers": [Self.event()], "concurrency": ["kind": "queue"]],
      steps: [Self.shell("a", "true", ["when": "trigger.payload == 1"])])
    for _ in 0...100 { _ = try emit() }
  }

  /// 定義を直しても、内容の同じきっかけは再開しない。知らせないと、直した AI が、動くようになったと判断する。
  func testRegisteringTellsWhichTriggersStayStopped() throws {
    openRunner()
    serveControl()
    try registerWithAStoppedTrigger()
    let definition = orb(["get", "job"]).stdout

    for (event, isStopped) in [("pushed", true), ("tagged", false)] {
      try definition.replacingOccurrences(of: "pushed", with: event)
        .write(toFile: path("job.json"), atomically: true, encoding: .utf8)
      let version = try XCTUnwrap(runner.store.job(JobStoreTests.key("job"))?.version)
      let source = ["--file", path("job.json"), "--workspace", Self.workspace.uuidString]
      for args in [["dry-run"], ["set", "--version", "\(version)"]] {
        let told = orb(args + source).stderr
        XCTAssertEqual(told.contains("stopped-trigger: e "), isStopped, "\(args) \(event): \(told)")
      }
    }
  }

  func testAStoppedTriggerIsShownUntilTheJobIsEnabled() throws {
    openRunner()
    serveControl()
    try registerWithAStoppedTrigger()

    let reason = "started 100 times in 10 minutes"
    XCTAssertEqual(rows(orb(["list"]).stdout)[0][4], "stopped-trigger")
    let shown = orb(["get", "job"]).stderr
    XCTAssertTrue(shown.contains("trigger e: stopped; \(reason)\n"), shown)
    let refused = rows(orb(["emit", "pushed"], status: 1).stdout)
    XCTAssertEqual(refused, [["job", "e", "stopped", "-", reason]])

    orb(["enable", "job"])
    XCTAssertEqual(rows(orb(["list"]).stdout)[0][4], "-")
    let resumed = orb(["get", "job"]).stderr
    XCTAssertTrue(resumed.contains("trigger e: active\n"), resumed)
    XCTAssertEqual(rows(orb(["emit", "pushed"]).stdout)[0][2], "accepted")
  }

  /// 起動するはずのきっかけが起動しなかったときだけ、失敗で終わる。受け取るきっかけが無いことは、失敗にしない。
  func testEmitTellsWhatEachTriggerDid() throws {
    openRunner()
    serveControl()
    for (job, when) in [("deploy", "trigger.payload.n > 1"), ("log", "trigger.payload.n == 1")] {
      try register(
        job, ["triggers": [Self.event(["when": when])]],
        steps: [Self.shell("a", "echo \"$N\"", ["env": ["N": "{{trigger.payload.n}}"]])])
    }

    let emitted = rows(orb(["emit", "pushed", "--payload", #"{"n":2}"#]).stdout)
    XCTAssertEqual(
      emitted.map { Array($0.prefix(3)) },
      [["deploy", "e", "accepted"], ["log", "e", "notMatched"]])
    orb(["wait", emitted[0][3]])
    XCTAssertTrue(orb(["log", emitted[0][3]]).stdout.contains("\n2\n"))

    let unheard = orb(["emit", "tagged"])
    XCTAssertEqual(unheard.stdout, "")
    XCTAssertTrue(unheard.stderr.contains("tagged"), unheard.stderr)

    let failed = rows(orb(["emit", "pushed", "--payload", #"{"n":"x"}"#], status: 1).stdout)
    XCTAssertEqual(failed[0].prefix(3), ["deploy", "e", "failed"])
    XCTAssertTrue(failed[0][4].hasPrefix("when: "), "\(failed)")
    XCTAssertTrue(orb(["show", failed[0][3]]).stdout.contains("skipped"), "\(failed)")
  }

  /// 始まっていない実行の数は、1 ページの件数によらない。
  func testRunsShowsPageByPageWhatEachRunWaitsFor() throws {
    openRunner()
    serveControl()
    let gate = try CommandGate()
    let port: JobFields = ["resources": ["port"]]
    try register("holder", port, steps: [Self.shell("a", gate.wait)])
    try register("job", ["concurrency": ["kind": "queue"]], steps: [Self.shell("a", "true", port)])
    let runs = try ["holder", "job", "job", "job"].map { try start($0).uuidString }
    func waits(_ outcome: ControlProcess.Outcome) -> [[String]] {
      rows(outcome.stdout).map { [$0[0], $0[8]] }
    }

    let first = orb(["runs", "--limit", "1"])
    XCTAssertEqual(waits(first), [[runs[3], "previousRun"]])
    XCTAssertTrue(first.stderr.contains("runs waiting to start: 2\n"), first.stderr)
    let hint = try XCTUnwrap(first.stderr.range(of: "--before "), first.stderr)
    let cursor = String(first.stderr[hint.upperBound...].prefix(while: \.isNumber))
    let rest = orb(["runs", "--before", cursor])
    XCTAssertEqual(
      waits(rest), [[runs[2], "previousRun"], [runs[1], "a:port"], [runs[0], "-"]])

    let shown = orb(["show", runs[1]]).stdout
    XCTAssertTrue(shown.contains("\nwaits: a:port\nwaitingRuns: 2\n"), shown)
  }

  /// 長く待つ間に、Orbe が終了することがある。
  func testAWaitCutOffByTheEndOfOrbeSaysSo() throws {
    openRunner()
    serveControl()
    let gate = try CommandGate()
    try register("job", steps: [Self.shell("a", gate.wait)])
    let run = try start("job")
    let runner = runner
    let stopWhenWaiting = Timer.scheduledTimer(withTimeInterval: 0.01, repeats: true) { timer in
      MainActor.assumeIsolated {
        guard !runner.runWaiters.isEmpty else { return }
        timer.invalidate()
        ControlServer.shared.stop()
      }
    }
    defer { stopWhenWaiting.invalidate() }

    let outcome = orb(["wait", run.uuidString], status: 1)

    XCTAssertEqual(outcome.stdout, "")
    XCTAssertTrue(outcome.stderr.contains("connection closed before the response"), outcome.stderr)
    XCTAssertTrue(outcome.stderr.contains("Orbe may have quit"), outcome.stderr)
  }

  /// 制御文字は、応答の中で 6 倍の長さになる。1 度に返せない分は、古い記録から省く。
  func testTheLongestOutputsAreReadableFromTheNewestAttempt() throws {
    openRunner()
    serveControl()
    try register("job", steps: [JobStoreTests.command("a")])
    let job = try JobStoreTests.define("job")
    var stored = StoredJobRunner(runner.store, now: Date())
    let run = try stored.start(job)
    let output = StepOutput(String(repeating: "\u{1}", count: StepOutput.limit))
    let end = StepAttemptEnd(succeeded: false, output: output, errorOutput: output)
    try stored.finish(run, "a", end)
    for _ in 0..<2 {
      try stored.operate(run) { try $0.rerun() }
      try stored.finish(run, "a", end)
    }

    let outcome = orb(["log", run.uuidString, "--tail-bytes", "\(StepOutput.limit)", "--json"])

    let log = try JSONSerialization.jsonObject(with: Data(outcome.stdout.utf8)) as? [String: Any]
    let attempts = try XCTUnwrap(log?["attempts"] as? [[String: Any]])
    XCTAssertEqual(attempts.last?["attempt"] as? Int, 3)
    let text = (attempts.last?["stdout"] as? [String: Any])?["text"] as? String
    XCTAssertEqual(text?.utf8.count, StepOutput.limit)
    XCTAssertLessThan(attempts.count, 3)
    XCTAssertEqual(log?["truncated"] as? Bool, true)
  }

  // MARK: - 操作

  func testPlannedRunsCanBeOperated() throws {
    openRunner { JobStoreTests.base }
    serveControl()
    let rule: JobFields = ["kind": "interval", "minutes": 60, "from": "2027-01-15T00:00:00Z"]
    try register(
      "job", ["triggers": [["id": "hourly", "kind": "schedule", "rule": rule]]],
      steps: [Self.shell("a", "true")])
    func plans() -> [String: [String]] {
      let plans = rows(orb(["plans", "job", "--days", "1"]).stdout)
      return Dictionary(uniqueKeysWithValues: plans.map { ($0[3], Array($0[4...5])) })
    }
    let times = plans().keys.sorted()
    func operate(_ action: String, _ time: Int, _ more: [String] = []) -> String {
      orb([action, "job", "--trigger", "hourly", "--at", times[time]] + more).stdout
    }

    for time in [0, 1] { _ = operate("hold", time) }
    _ = operate("release", 1)
    _ = operate("skip", 2)
    _ = operate("reschedule", 3, ["--to", times[4]])
    let run = operate("run-now", 5).trimmingCharacters(in: .newlines)

    let changed = plans()
    XCTAssertEqual(
      (0...5).map { changed[times[$0]] },
      [
        [times[0], "held"], [times[1], "planned"], [times[2], "skipped"], [times[4], "planned"],
        [times[4], "planned"], [times[5], "started"],
      ])
    orb(["wait", run])
  }

  func testStepsAndRunsCanBeOperated() throws {
    openRunner()
    serveControl()
    let gate = try CommandGate()
    try register(
      "job", ["concurrency": ["kind": "queue"]],
      steps: [
        Self.shell("a", gate.wait), Self.shell("b", "true", ["dependsOn": ["a"]]),
        Self.shell("c", "true", ["dependsOn": ["b"]]),
        Self.shell("d", "true", ["dependsOn": ["c"]]),
      ])
    let (started, waiting) = (try start("job"), try start("job"))
    let run = started.uuidString

    for (action, step) in [("hold", "b"), ("hold", "c"), ("release", "c"), ("skip", "d")] {
      orb([action, run, "--step", step])
    }
    let steps = try stored(started).steps
    XCTAssertEqual(["b", "c", "d"].map { steps[$0]?.mark }, [.hold, nil, .skip])

    XCTAssertEqual(orb(["open-conversation", run, "--step", "b"]).stdout, "7\n")
    orb(["open-conversation", run, "--step", "none"], status: 1)

    XCTAssertEqual(orb(["cancel-waiting", "job"]).stdout, "ok: cancel-waiting job (runs: 1)\n")
    XCTAssertEqual(try stored(waiting).status, .cancelled)

    orb(["cancel", run])
    XCTAssertTrue(orb(["wait", run], status: 4).stdout.hasPrefix("cancelled\t"))
  }
}
