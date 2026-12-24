import Darwin
import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 動いているコマンドを止めている途中で Orbe が消えても、次の起動で、残ったプロセスを止めてから次へ進むこと。
extension JobRunnerTests {
  /// 起動したシェルが先に終わり、環境変数を読めない macOS 付属のプログラムだけが残る。Orbe が止める経路ごとに確かめる。
  func testProcessesLeftByAnInterruptedStopAreStoppedBeforeTheNextRunStarts() throws {
    try interruptStop("cancel") { try runner.cancel($0) }
    try interruptStop("timeout", ["timeoutSeconds": 60]) { _ in try pass(60, "時間の上限") }
    try interruptStop("idle", ["idleTimeoutSeconds": 10]) { _ in try pass(10, "無出力の上限") }
    try interruptStop("exit") { _ in
      FileManager.default.createFile(atPath: path("exit.go"), contents: nil)
    }
    try interruptStop("quit") { _ in _ = runner.beginShutdown() }
  }

  /// `name.go` ができると、起動したシェルが自分で終わる。
  private func interruptStop(
    _ name: String, _ fields: JobFields = [:], stop: (UUID) throws -> Void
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

    try stop(holder)

    pumpMain(until: { ProcessGroupRecord(leader: leader) == nil }, "\(name): シェルが終わらない")
    pumpMain(
      until: {
        (try? runner.store.openAttempts().first?.processGroup)?.members
          .contains { $0.pid == left } == true
      }, "\(name): 残った子が保存されない")
    runner.close()
    XCTAssertEqual(kill(left, 0), 0, "\(name): 前提: 子が残っている")

    reopenStoppingLeftovers()

    XCTAssertEqual(try ended(next).result("a")?.output, "alone", name)
    XCTAssertEqual(try stored(holder).status, .cancelled, name)
    runner.close()
  }

  /// 保存できないまま止め始めると、途中で Orbe が消えたときに、残ったプロセスを証明できない。
  func testACommandThatCannotBeSavedWhileQuittingIsLeftToTheNextStart() throws {
    openRunner(isTimed: true)
    try register(
      "holder", Self.port, steps: [Self.shell("a", "\(stubbornSleep(pidIn: "pid")); wait")])
    try register("next", Self.port, steps: [checkingStep(pidIn: "pid")])
    let holder = try start("holder")
    for name in ["pid", "pid.ready"] { awaitFile(name) }
    let next = try start("next")
    let left = try pid(in: "pid")
    defer { kill(left, SIGKILL) }
    try blockSaving()

    _ = runner.beginShutdown()

    guard case .running(let process)? = runner.commands.values.first?.state else {
      return XCTFail("前提: コマンドが動いている")
    }
    // 保存を要求し終え、保存を試みた後の続きが済むのを待つ。
    process.stopSignalSync()
    var isSaved = false
    DispatchQueue.main.async { isSaved = true }
    pumpMain(until: { isSaved }, "保存を試みている")
    process.stopSignalSync()
    let killing = clock.timerNow + JobCommand.grace.kill
    XCTAssertFalse(
      clock.scheduled.contains { abs($0.deadline - killing) < 0.001 }, "保存できないまま止め始めている")
    try unblockSaving()
    runner.close()

    reopenStoppingLeftovers()

    XCTAssertEqual(try ended(next).result("a")?.output, "alone")
    XCTAssertEqual(try stored(holder).status, .cancelled)
  }
}
