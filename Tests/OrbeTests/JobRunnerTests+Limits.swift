import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 終わらないコマンドの打ち切りと再試行。手で進める時計の上で確かめる。
extension JobRunnerTests {
  /// 今から `seconds` 後の予約が張られるのを待ち、そこまで時刻を進める。
  func pass(
    _ seconds: TimeInterval, _ message: String, file: StaticString = #filePath, line: UInt = #line
  ) throws {
    clock.advance(to: try reservation(after: seconds, message, file: file, line: line).deadline)
  }

  /// 今から `seconds` 後の予約が張られるのを待って返す。
  private func reservation(
    after seconds: TimeInterval, _ message: String, file: StaticString = #filePath,
    line: UInt = #line
  ) throws -> ManualClock.Reservation {
    let deadline = clock.timerNow + seconds
    return try XCTUnwrap(
      clock.awaitReservation(where: {
        $0.owner == timers.id && abs($0.deadline - deadline) < 0.001
      }), message, file: file, line: line)
  }

  func testEveryLimitEndsACommandThatDoesNot() throws {
    openRunner(isTimed: true)
    let gate = try CommandGate()
    let limits: [(JobFields, TimeInterval)] = [
      (["timeoutSeconds": 60], 60), (["idleTimeoutSeconds": 10], 10),
    ]
    for (fields, seconds) in limits {
      try register("job", steps: [Self.shell("a", gate.wait, fields)])
      let id = try start("job")

      try pass(seconds, "\(seconds) 秒後の打ち切り")

      let run = try ended(id)
      XCTAssertEqual(run.status, .failed)
      XCTAssertNotNil(run.steps["a"]?.reason)
    }
  }

  /// 24 時間を進めると、1 秒ごとのグループの記録の更新がすべて走り、長くかかる。打ち切りの予約だけを確かめる。
  func testACommandWithoutALimitIsLimitedToOneDay() throws {
    openRunner(isTimed: true)
    let gate = try CommandGate()
    try register("job", steps: [Self.shell("a", gate.wait)])
    _ = try start("job")

    _ = try reservation(after: 24 * 60 * 60, "24 時間後の打ち切り")
  }

  func testATimedOutCommandIsStoppedWithItsChildrenAndRetriedTheGivenTimes() throws {
    openRunner(isTimed: true)
    let gate = try CommandGate()
    try register(
      "job",
      steps: [
        Self.shell(
          "a", "(\(gate.wait)) & \(record("$!", in: "child")); wait",
          ["timeoutSeconds": 60, "retry": ["count": 1, "delaySeconds": 30]])
      ])
    let id = try start("job")
    for attempt in 1...2 {
      awaitFile("child")
      let child = try pid(in: "child")
      try FileManager.default.removeItem(atPath: path("child"))
      try pass(60, "\(attempt) 回目の打ち切り")
      assertGone(child)
      if attempt == 1 { try pass(30, "再試行までの間") }
    }

    XCTAssertEqual(try ended(id).status, .failed)
    XCTAssertEqual(try attempts(id).map(\.end?.succeeded), [false, false])
  }

  /// 子が出力を閉じないコマンドは、待ってから子を止める。結果は成功のまま、出力が欠けているかもしれないことを理由に残す。
  func testACommandWhoseChildKeepsTheOutputOpenSucceedsWithAReason() throws {
    openRunner(isTimed: true)
    try register(
      "job",
      steps: [
        Self.shell(
          "open",
          "(trap '' TERM; touch '\(path("ready"))'; exec sleep 30) & \(record("$!", in: "child")); "
            + "until [ -e '\(path("ready"))' ]; do sleep 0.05; done; echo out"),
        Self.shell(
          "closed", "sleep 30 > /dev/null 2>&1 & echo out", ["dependsOn": ["open"]]),
      ])
    let id = try start("job")
    awaitFile("ready")

    try pass(JobCommand.grace.drain, "出力が閉じるのを待つ時間")
    try pass(JobCommand.grace.kill, "SIGKILL までの時間")

    let run = try ended(id)
    XCTAssertEqual(run.statuses, ["open": .succeeded, "closed": .succeeded])
    XCTAssertEqual(run.result("open")?.output, "out")
    let reason = try XCTUnwrap(run.steps["open"]?.reason)
    XCTAssertEqual(try attempts(id, "open").map(\.end?.reason), [reason])
    XCTAssertNil(run.steps["closed"]?.reason, "出力を閉じた子を止めても、出力は欠けない")
    assertGone(try pid(in: "child"))
  }

  /// 再試行を待つ間は、止めるプロセスが無い。中断は、待たずに効く。
  func testCancellingBetweenAttemptsEndsTheRunWithoutAnotherAttempt() throws {
    openRunner(isTimed: true)
    let retry: JobFields = ["retry": ["count": 1, "delaySeconds": 3600]]
    for job in ["cancelled", "kept"] {
      try register(job, steps: [Self.shell("a", "exit 1", retry)])
    }
    let (id, kept) = (try start("cancelled"), try start("kept"))
    pumpMain(
      until: { [id, kept].allSatisfy { (try? attempts($0).first?.end) != nil } },
      "前提: 1 回目が終わっている")

    try runner.cancel(id)

    XCTAssertEqual(try stored(id).status, .cancelled)
    clock.advance(by: 3600)
    XCTAssertEqual(try attempts(kept).count, 2, "前提: 中断しなければ、時刻を進めた呼び出しの中で再試行する")
    XCTAssertEqual(try attempts(id).count, 1)
  }

  func testATimedOutSubjobStopsTheRunItCalled() throws {
    openRunner(isTimed: true)
    let gate = try CommandGate()
    try register("child", steps: [Self.shell("a", "\(record("$$", in: "pid")); \(gate.wait)")])
    try register("parent", steps: [Self.subjob("s", "child", ["timeoutSeconds": 60])])
    let id = try start("parent")
    awaitFile("pid")

    try pass(60, "subjob の打ち切り")

    let run = try ended(id)
    XCTAssertEqual(run.statuses, ["s": .failed])
    XCTAssertNotNil(run.steps["s"]?.reason)
    XCTAssertEqual(try stored(XCTUnwrap(run.steps["s"]?.calledRun)).status, .cancelled)
    assertGone(try pid(in: "pid"))
  }

  /// 前の試行の上限が残っていると、やり直した実行を、途中で打ち切る。
  func testTheLimitOfARerunSubjobIsCountedFromItsNewStart() throws {
    openRunner(isTimed: true)
    let gate = try CommandGate()
    let once = path("once")
    try register(
      "child",
      steps: [Self.shell("a", "[ -e '\(once)' ] || { touch '\(once)'; exit 1; }; \(gate.wait)")])
    try register("parent", steps: [Self.subjob("s", "child", ["timeoutSeconds": 60])])
    let id = try start("parent")
    let called = try XCTUnwrap(ended(id).steps["s"]?.calledRun)
    clock.advance(by: 30)
    _ = try runner.rerun(id)

    clock.advance(by: 30)
    XCTAssertFalse(try stored(called).cancelRequested, "やり直す前の上限で打ち切っている")

    clock.advance(by: 30)
    XCTAssertTrue(try stored(called).cancelRequested)
    XCTAssertEqual(try ended(id).status, .failed)
  }
}
