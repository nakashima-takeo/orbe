import Darwin
import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 終了と workspace の削除の前に、中断してよいかを確認する実行の数と、終了の確認から終了までの流れ。
extension JobRunnerTests {
  /// 終了で中断される実行だけを、いちばん外側の実行で数える。残る実行まで数えると、待っているだけのジョブで確認が出続ける。
  func testOnlyRunningOutermostRunsAreCountedForConfirmation() throws {
    openRunner()
    let gate = try CommandGate()
    let other = UUID()
    folders[other] = folders[Self.workspace]
    let queue: JobFields = ["concurrency": ["kind": "queue"]]
    try register("child", steps: [Self.shell("a", gate.wait)])
    try register("parent", queue, steps: [Self.subjob("s", "child")])
    try register("child", steps: [Self.shell("a", gate.wait)], in: other)
    XCTAssertEqual(runner.runsToConfirm(in: nil), 0)

    _ = try start("parent")
    let waiting = try start("parent")
    XCTAssertEqual(try stored(waiting).status, .queued)
    _ = try runner.start(JobKey(workspace: other, id: "child"))

    XCTAssertEqual(runner.runsToConfirm(in: nil), 2)
    XCTAssertEqual(runner.runsToConfirm(in: Self.workspace), 1)
  }

  /// 取り消せば、ジョブは動き続ける。確定すれば、コマンドが止まってから終了する。
  func testQuittingAsksFirstAndWaitsForTheCommandToEnd() throws {
    openRunner()
    let gate = try CommandGate()
    try register("job", steps: [Self.shell("a", "\(record("$$", in: "pid")); \(gate.wait)")])
    let id = try start("job")
    awaitFile("pid")
    let command = try pid(in: "pid")
    let delegate = AppDelegate()
    var asked: [[HarnessCloseGate.BusyKind]] = []
    var isConfirmed = false
    var isRunningAtReply: [Bool] = []
    delegate.hasTerminalProcessForQuit = { false }
    delegate.confirmBusy = { kinds, _ in
      asked.append(kinds)
      return isConfirmed
    }
    delegate.replyToShouldTerminate = { _ in isRunningAtReply.append(kill(command, 0) == 0) }

    XCTAssertEqual(
      delegate.handleShouldTerminate(windowController: nil, jobRunner: runner), .terminateCancel)
    XCTAssertFalse(try stored(id).cancelRequested, "取り消したのに、ジョブを止めている")

    isConfirmed = true
    XCTAssertEqual(
      delegate.handleShouldTerminate(windowController: nil, jobRunner: runner), .terminateLater)
    pumpMain(until: { !isRunningAtReply.isEmpty }, "終了が確定しない")

    XCTAssertEqual(isRunningAtReply, [false], "コマンドが止まる前に終了を確定している")
    XCTAssertEqual(asked, [[.job], [.job]])
    XCTAssertEqual(try stored(id).status, .cancelled)
  }

  /// 空き容量が無いと、コマンドのプロセスを保存できない。止めずに終了すると、空き容量を使い切っているコマンドが動き続ける。
  func testQuittingStopsTheCommandWithinTheLimitEvenIfItCannotBeSaved() throws {
    openRunner(isTimed: true)
    try register("job", steps: [Self.shell("a", "\(stubbornSleep(pidIn: "pid")); wait")])
    _ = try start("job")
    for name in ["pid", "pid.ready"] { awaitFile(name) }
    let child = try pid(in: "pid")
    defer { kill(child, SIGKILL) }
    let delegate = AppDelegate()
    var isRunningAtReply: [Bool] = []
    delegate.hasTerminalProcessForQuit = { false }
    delegate.confirmBusy = { _, _ in true }
    delegate.replyToShouldTerminate = { _ in isRunningAtReply.append(kill(child, 0) == 0) }
    try blockSaving()
    let began = clock.timerNow

    XCTAssertEqual(
      delegate.handleShouldTerminate(windowController: nil, jobRunner: runner), .terminateLater)
    try pass(JobCommand.grace.kill, "SIGKILL までの時間")
    pumpMain(until: { !isRunningAtReply.isEmpty }, "終了が確定しない")

    XCTAssertEqual(isRunningAtReply, [false], "子が残っている")
    XCTAssertLessThan(clock.timerNow - began, delegate.shutdownLimit)
  }
}
