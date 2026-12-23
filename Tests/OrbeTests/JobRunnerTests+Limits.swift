import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 終わらないコマンドの打ち切りと再試行。手で進める時計の上で確かめる。
extension JobRunnerTests {
  /// 今から `seconds` 後の予約が張られるのを待ち、そこまで時刻を進める。
  private func pass(
    _ seconds: TimeInterval, _ message: String, file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let deadline = clock.timerNow + seconds
    let reservation = try XCTUnwrap(
      clock.awaitReservation(where: {
        $0.owner == timers.id && abs($0.deadline - deadline) < 0.001
      }), message, file: file, line: line)
    clock.advance(to: reservation.deadline)
  }

  /// 上限を書かないコマンドも、24 時間で打ち切る。
  func testEveryLimitEndsACommandThatDoesNot() throws {
    openRunner(isTimed: true)
    let gate = try CommandGate()
    let limits: [(JobFields, TimeInterval)] = [
      (["timeoutSeconds": 60], 60), (["idleTimeoutSeconds": 10], 10), ([:], 24 * 60 * 60),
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

  /// 再試行を待つ間は、止めるプロセスが無い。中断は、待たずに効く。
  func testCancellingBetweenAttemptsEndsTheRunWithoutAnotherAttempt() throws {
    openRunner(isTimed: true)
    try register(
      "job", steps: [Self.shell("a", "exit 1", ["retry": ["count": 1, "delaySeconds": 3600]])])
    let id = try start("job")
    pumpMain(until: { (try? attempts(id).first?.end) != nil }, "前提: 1 回目が終わっている")

    try runner.cancel(id)

    XCTAssertEqual(try stored(id).status, .cancelled)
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
}
