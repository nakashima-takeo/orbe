import Darwin
import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// コマンドが動いている間や、止めている途中で Orbe が強制終了しても、次の起動で、残ったプロセスを止めてから次へ進むこと。
extension JobRunnerTests {
  /// 起動したシェルが先に終わり、環境変数を読めない macOS 付属のプログラムだけが残る。Orbe が止める経路ごとに確かめる。
  func testProcessesLeftByAnInterruptedStopAreStoppedBeforeTheNextRunStarts() throws {
    try leaveAProcess("cancel") { try runner.cancel($0) }
    try leaveAProcess("timeout", ["timeoutSeconds": 60]) { _ in try pass(60, "時間の上限") }
    try leaveAProcess("idle", ["idleTimeoutSeconds": 10]) { _ in try pass(10, "無出力の上限") }
    try leaveAProcess("exit") { holder in
      let record = try groupRecord(try runningGroup(), of: holder)
      let exiting = mach_absolute_time()
      endShell("exit")
      // シェルの終了は、テストと `BackgroundProcess` に別々に届く。記録が更新されてから、強制終了する。
      pumpMain(until: { record.time.map { $0 > exiting } == true }, "シェルが終わった後に更新していない")
    }
    try leaveAProcess("quit") { _ in _ = runner.beginShutdown() }
  }

  /// 強制終了の後に、起動したシェルが自分で終わる。止める処理は一度も動かないので、動いている間の更新だけで証明する。
  func testProcessesLeftByACommandThatEndedAfterACrashAreStoppedBeforeTheNextRunStarts() throws {
    try leaveAProcess("crash", endsAfterCrash: true) { _ in clock.advance(by: 1) }
  }

  /// 止めた後の記録を保存できない。中断にするのは、空き容量ができて、保存できてから。
  func testLeftoverProcessesAreStoppedOnAFullDisk() throws {
    openRunner(isTimed: true)
    try register(
      "holder", Self.port, steps: [Self.shell("a", "\(stubbornSleep(pidIn: "pid")); wait")])
    try register("next", Self.port, steps: [checkingStep(pidIn: "pid")])
    let holder = try start("holder")
    for name in ["pid", "pid.ready"] { awaitFile(name) }
    let next = try start("next")
    let left = try pid(in: "pid")
    defer { kill(left, SIGKILL) }
    try crash()

    var restarted = ManualClock()
    try withFullDisk(in: jobsFolder()) {
      restarted = reopenStoppingLeftovers()

      assertGone(left)
      XCTAssertEqual(try stored(holder).status, .running, "前提: 保存できていない")
    }
    restarted.advance(by: JobRunner.saveRetryInterval)

    XCTAssertEqual(try ended(next).result("a")?.output, "alone")
    XCTAssertEqual(try stored(holder).status, .cancelled)
  }

  /// `leaveAProcess` のシェルが自分で終わるようにする。
  private func endShell(_ name: String) {
    FileManager.default.createFile(atPath: path(name + ".go"), contents: nil)
  }

  /// `act` の後、シェルが終わるのを待ってから強制終了する。`endsAfterCrash` なら、強制終了してから、シェルを終わらせる。
  private func leaveAProcess(
    _ name: String, _ fields: JobFields = [:], endsAfterCrash: Bool = false,
    _ act: (UUID) throws -> Void
  ) throws {
    openRunner(isTimed: true)
    let script =
      "\(stubbornSleep(pidIn: name)); "
      + "until [ -e '\(path(name + ".go"))' ]; do /bin/sleep 0.05; done"
    try register("holder", Self.port, steps: [Self.shell("a", script, fields)])
    try register("next", Self.port, steps: [checkingStep(pidIn: name)])
    let holder = try start("holder")
    for file in [name, name + ".ready"] { awaitFile(file) }
    let next = try start("next")
    let (leader, left) = (try runningGroup(), try pid(in: name))
    defer { kill(left, SIGKILL) }

    try act(holder)

    if endsAfterCrash {
      try crash()
      endShell(name)
    }
    pumpMain(until: { reapIfExited(leader) }, "\(name): シェルが終わらない")
    if !endsAfterCrash { try crash() }
    XCTAssertEqual(kill(left, 0), 0, "\(name): 前提: 子が残っている")

    reopenStoppingLeftovers()

    XCTAssertEqual(try ended(next).result("a")?.output, "alone", name)
    XCTAssertEqual(try stored(holder).status, .cancelled, name)
    runner.close()
  }
}
