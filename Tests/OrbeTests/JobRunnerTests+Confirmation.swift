import Darwin
import OrbeJobCore
import OrbeTestSupport
import XCTest

@testable import Orbe

extension JobRunnerTests {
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

  func testQuittingAsksFirstAndWaitsForTheCommandToEnd() throws {
    try assertQuitStopsCommand(launchMode: .interactive, expectsConfirmation: true)
  }

  func testBackgroundQuitStopsTheCommandWithoutConfirmation() throws {
    try assertQuitStopsCommand(launchMode: .backgroundOnly, expectsConfirmation: false)
  }

  private func assertQuitStopsCommand(launchMode: AppLaunchMode, expectsConfirmation: Bool) throws {
    openRunner()
    let gate = try CommandGate()
    try register("job", steps: [Self.shell("a", "\(record("$$", in: "pid")); \(gate.wait)")])
    let id = try start("job")
    awaitFile("pid")
    let command = try pid(in: "pid")
    XCTAssertEqual(runner.runsToConfirm(in: nil), 1)
    let delegate = AppDelegate.failingOnConfirmation(launchMode: launchMode)
    var asked: [[HarnessCloseGate.BusyKind]] = []
    var isConfirmed = false
    var replies: [Bool] = []
    delegate.confirmBusy = { kinds, _ in
      asked.append(kinds)
      return isConfirmed
    }
    delegate.replyToShouldTerminate = { shouldTerminate in
      XCTAssertTrue(kill(command, 0) == -1 && errno == ESRCH)
      replies.append(shouldTerminate)
    }

    if expectsConfirmation {
      XCTAssertEqual(
        delegate.handleShouldTerminate(for: .quit, windowController: nil, jobRunner: runner),
        .terminateCancel)
      XCTAssertEqual(asked, [[.job]])
      XCTAssertFalse(try stored(id).cancelRequested, "取り消したのに、ジョブを止めている")
      isConfirmed = true
    }

    XCTAssertEqual(
      delegate.handleShouldTerminate(for: .quit, windowController: nil, jobRunner: runner),
      .terminateLater)
    XCTAssertEqual(asked, expectsConfirmation ? [[.job], [.job]] : [])
    pumpMain(until: { delegate.terminationState == .readyToTerminate }, "ジョブ停止後の終了確定")

    XCTAssertEqual(replies, [true])
    XCTAssertEqual(try stored(id).status, .cancelled)
  }

  func testQuittingStopsTheCommandWithinTheLimitEvenIfItCannotBeSaved() throws {
    openRunner(isTimed: true)
    try register("job", steps: [Self.shell("a", "\(stubbornSleep(pidIn: "pid")); wait")])
    _ = try start("job")
    for name in ["pid", "pid.ready"] { awaitFile(name) }
    let child = try pid(in: "pid")
    defer { kill(child, SIGKILL) }
    let delegate = AppDelegate.failingOnConfirmation()
    var isRunningAtReply: [Bool] = []
    delegate.confirmBusy = { _, _ in true }
    delegate.replyToShouldTerminate = { _ in isRunningAtReply.append(kill(child, 0) == 0) }
    try blockSaving()
    let began = clock.timerNow

    XCTAssertEqual(
      delegate.handleShouldTerminate(for: .quit, windowController: nil, jobRunner: runner),
      .terminateLater)
    try pass(JobCommand.grace.kill, "SIGKILL までの時間")
    pumpMain(until: { !isRunningAtReply.isEmpty }, "終了が確定しない")

    XCTAssertEqual(isRunningAtReply, [false], "子が残っている")
    XCTAssertLessThan(clock.timerNow - began, delegate.shutdownLimit)
  }
}
