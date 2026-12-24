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

  /// 終了は、残ったプロセスが止まるのを待たない。保存せずに止め始めると、次の起動で証明できない。
  func testARecoveryThatCannotSaveWhileQuittingLeavesTheProcessesToTheNextStart() throws {
    openRunner(isTimed: true)
    try register(
      "holder", Self.port, steps: [Self.shell("a", "\(stubbornSleep(pidIn: "pid")); wait")])
    try register("next", Self.port, steps: [checkingStep(pidIn: "pid")])
    _ = try start("holder")
    for name in ["pid", "pid.ready"] { awaitFile(name) }
    let next = try start("next")
    let left = try pid(in: "pid")
    defer { kill(left, SIGKILL) }
    runner.close()

    var (isBlocked, saves) = (false, 0)
    launchRunner(clock: ManualClock().makeTimers().clock) {
      saves += 1
      return Date()
    }
    runner.store.whenSettled {
      isBlocked = (try? self.blockSaving()) != nil
      _ = self.runner.beginShutdown()
      saves = 0
    }
    pumpMain(until: { isBlocked && saves > 0 }, "回収が、止める前に保存を試みない")
    try unblockSaving()
    runner.close()

    reopenStoppingLeftovers()

    XCTAssertEqual(try ended(next).result("a")?.output, "alone")
  }
}
