import OrbeTestSupport
import XCTest

@testable import Orbe

final class BackgroundProcessTests: OrbeTestCase {
  let clock = ManualClock()
  lazy var runTimers = clock.makeTimers()
  static let elapsedLimit: TimeInterval = 30
  func spec(
    _ script: String, elapsed: TimeInterval = elapsedLimit,
    stdout: BackgroundProcess.Capture = .init(limit: 1 << 20, overflowStops: true),
    stderr: BackgroundProcess.Capture = .init(limit: 1 << 20, overflowStops: true),
    stdin: Data? = nil
  ) -> BackgroundProcess.Spec {
    BackgroundProcess.Spec(
      executable: "/bin/sh", arguments: ["-c", script],
      environment: ProcessInfo.processInfo.environment, directory: TestScratch.caseDir.path,
      stdin: stdin, elapsedLimit: elapsed, stdout: stdout, stderr: stderr)
  }

  func timed(_ spec: BackgroundProcess.Spec) -> BackgroundProcess {
    BackgroundProcess(spec, clock: runTimers.clock)
  }

  final class Pending {
    var outcome: BackgroundProcess.Outcome?
  }

  func start(_ process: BackgroundProcess) -> Pending {
    let pending = Pending()
    DispatchQueue.global().async {
      let outcome = process.run()
      DispatchQueue.main.async { pending.outcome = outcome }
    }
    return pending
  }

  func outcome(
    of pending: Pending, timeout: TimeInterval = 20, file: StaticString = #filePath,
    line: UInt = #line
  ) throws -> BackgroundProcess.Outcome {
    pumpMain(
      until: { pending.outcome != nil }, timeout: timeout, "run が返る", file: file, line: line)
    return try XCTUnwrap(pending.outcome, file: file, line: line)
  }

  private func run(
    _ process: BackgroundProcess, timeout: TimeInterval = 20
  ) throws -> (outcome: BackgroundProcess.Outcome, elapsed: TimeInterval) {
    let started = Date()
    let outcome = try outcome(of: start(process), timeout: timeout)
    return (outcome, Date().timeIntervalSince(started))
  }

  private func run(_ spec: BackgroundProcess.Spec) throws -> (
    outcome: BackgroundProcess.Outcome, elapsed: TimeInterval
  ) {
    try run(BackgroundProcess(spec))
  }

  private func text(_ captured: BackgroundProcess.Captured) -> String {
    String(bytes: captured.data, encoding: .utf8) ?? ""
  }

  func scratch(_ name: String) -> String {
    TestScratch.caseDir.appendingPathComponent(name).path
  }

  var pidFile: String { scratch("pid") }

  var recordPID: String { "echo $! > '\(pidFile).tmp'; mv '\(pidFile).tmp' '\(pidFile)'" }

  func touch(_ path: String) {
    FileManager.default.createFile(atPath: path, contents: nil)
  }

  func awaitFile(
    _ path: String, _ message: String, file: StaticString = #filePath, line: UInt = #line
  ) {
    pumpMain(
      until: { FileManager.default.fileExists(atPath: path) }, message, file: file, line: line)
  }

  private func pid(in path: String) throws -> pid_t {
    let text = try String(contentsOfFile: path, encoding: .utf8)
    return try XCTUnwrap(pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)))
  }

  func isAlive(pidIn path: String) throws -> Bool {
    kill(try pid(in: path), 0) == 0
  }

  private func isGone(pidIn path: String, within timeout: TimeInterval = 3) throws -> Bool {
    let pid = try pid(in: path)
    if sleepUntil(timeout, { kill(pid, 0) == -1 && errno == ESRCH }) { return true }
    kill(pid, SIGKILL)
    return false
  }

  func killProcess(pidIn path: String) {
    guard let pid = try? pid(in: path) else { return }
    kill(pid, SIGKILL)
  }

  func testExitCodeAndBothOutputsAreReturned() throws {
    let result = try run(spec("printf out; printf err >&2; exit 3"))

    XCTAssertEqual(result.outcome.ending, .exited(3))
    XCTAssertEqual(text(result.outcome.stdout), "out")
    XCTAssertEqual(text(result.outcome.stderr), "err")
  }

  func testDeathBySignalIsReported() throws {
    XCTAssertEqual(try run(spec("kill -KILL $$")).outcome.ending, .signaled(SIGKILL))
  }

  func testLaunchFailureIsReportedWithErrno() throws {
    var bad = spec("true")
    bad.executable = TestScratch.caseDir.appendingPathComponent("missing").path

    XCTAssertEqual(try run(bad).outcome.ending, .launchFailed(ENOENT))
  }

  func testStdinIsDeliveredAndClosed() throws {
    let result = try run(spec("cat", stdin: Data("依頼文".utf8)))

    XCTAssertEqual(result.outcome.ending, .exited(0))
    XCTAssertEqual(text(result.outcome.stdout), "依頼文")
  }

  func testStdinWithoutDataIsEmpty() throws {
    let result = try run(spec("cat; echo end", elapsed: 5))

    XCTAssertEqual(result.outcome.ending, .exited(0))
    XCTAssertEqual(text(result.outcome.stdout), "end\n")
  }

  func testOnlyStandardDescriptorsAreInherited() throws {
    var fds: [Int32] = [0, 0]
    XCTAssertEqual(pipe(&fds), 0, "前提: CLOEXEC の付いていない fd をこのプロセスが持っている")
    defer { fds.forEach { close($0) } }

    let result = try run(spec("/usr/sbin/lsof -a -p $$ -d 0-1023 -F f; true"))

    let open = text(result.outcome.stdout).split(separator: "\n").filter { $0.hasPrefix("f") }
    XCTAssertEqual(open, ["f0", "f1", "f2"])
  }

  func testStdoutOverflowStopsTheRun() throws {
    let result = try run(
      spec(
        "head -c 100000 /dev/zero; sleep 30",
        stdout: .init(limit: 1000, overflowStops: true)))

    XCTAssertEqual(result.outcome.ending, .limited(.output))
    XCTAssertEqual(result.outcome.stdout.data.count, 1000)
    XCTAssertTrue(result.outcome.stdout.truncated)
    XCTAssertLessThan(result.elapsed, 5)
  }

  func testStderrOverflowWithoutStopKeepsRunning() throws {
    let result = try run(
      spec(
        "head -c 5000 /dev/zero >&2; echo done", stderr: .init(limit: 100, overflowStops: false)))

    XCTAssertEqual(result.outcome.ending, .exited(0))
    XCTAssertEqual(result.outcome.stderr.data.count, 100)
    XCTAssertTrue(result.outcome.stderr.truncated)
    XCTAssertEqual(text(result.outcome.stdout), "done\n")
  }

  func testStopBeforeRunNeverLaunches() throws {
    let process = BackgroundProcess(spec("echo launched > \(pidFile)"))
    process.stop()

    XCTAssertEqual(try run(process).outcome.ending, .stopped)
    XCTAssertFalse(FileManager.default.fileExists(atPath: pidFile))
  }

  func testStoppedChildReceivesTerm() throws {
    let marker = scratch("term")
    let ready = scratch("ready")
    let process = BackgroundProcess(
      spec("trap 'echo got > \(marker); exit 0' TERM; sleep 30 & : > '\(ready)'; wait"))
    let pending = start(process)
    awaitFile(ready, "前提: 子が SIGTERM の trap を設定している")

    process.stop()

    XCTAssertEqual(try outcome(of: pending).ending, .stopped)
    XCTAssertTrue(FileManager.default.fileExists(atPath: marker), "SIGKILL を待たずに trap が走る")
  }

  func testChildDoesNotInheritIgnoredSigpipe() throws {
    let previous = signal(SIGPIPE, SIG_IGN)
    defer { signal(SIGPIPE, previous) }

    XCTAssertEqual(try run(spec("kill -PIPE $$; exit 0")).outcome.ending, .signaled(SIGPIPE))
  }

  func testChildIgnoringTermIsKilled() throws {
    let ready = scratch("ready")
    let process = timed(spec("trap '' TERM; : > '\(ready)'; sleep 30"))
    let pending = start(process)
    awaitFile(ready, "前提: 子が SIGTERM を無視している")
    let limit = try awaitLimit(expected: Self.elapsedLimit)

    process.stop()
    let grace = try awaitGrace(before: limit, "止めた後、上限より手前の期限で、SIGKILL までの猶予の予約が張られる")
    clock.advance(to: grace.deadline)

    XCTAssertEqual(try outcome(of: pending).ending, .stopped)
  }

  func testLimitStopsGrandchildren() throws {
    let pending = start(timed(spec("sleep 30 & \(recordPID); wait")))
    awaitFile(pidFile, "前提: 孫が起動している")
    clock.advance(to: try awaitLimit(expected: Self.elapsedLimit).deadline)

    XCTAssertEqual(try outcome(of: pending).ending, .limited(.elapsed))
    XCTAssertTrue(try isGone(pidIn: pidFile))
  }

  func testNormalExitCleansUpBackgroundGrandchildren() throws {
    let result = try run(spec("sleep 30 >/dev/null 2>&1 & echo $! > \(pidFile); exit 0"))

    XCTAssertEqual(result.outcome.ending, .exited(0))
    XCTAssertTrue(try isGone(pidIn: pidFile))
  }

  private func awaitDrainGrace(
    ready: String, file: StaticString = #filePath, line: UInt = #line
  ) throws -> ManualClock.Reservation {
    awaitFile(ready, "前提: 孫が準備を終えている", file: file, line: line)
    let limit = try awaitLimit(expected: Self.elapsedLimit, file: file, line: line)
    touch(scratch("exit"))
    return try awaitGrace(
      before: limit, "子が終わった後、上限より手前の期限で、汲み出しの猶予の予約が張られる", file: file, line: line)
  }

  var exitOnSignal: String {
    "while [ ! -e '\(scratch("exit"))' ] && [ -d '\(TestScratch.caseDir.path)' ]; do sleep 0.05; done;"
      + " exit 0"
  }

  func testGrandchildIgnoringTermAndHoldingPipeIsKilled() throws {
    let ready = scratch("ready")
    let pending = start(
      timed(
        spec("(trap '' TERM; : > '\(ready)'; exec sleep 30) & \(recordPID); \(exitOnSignal)")))
    let drain = try awaitDrainGrace(ready: ready)
    XCTAssertTrue(
      try isAlive(pidIn: pidFile), "前提: 孫は SIGTERM を無視して、pipe を握ったまま生きている（EOF は来ていない）")

    clock.advance(to: drain.deadline)
    let grace = try XCTUnwrap(
      clock.awaitReservation(where: { $0.owner == runTimers.id && $0.id > drain.id }),
      "汲み出しの猶予の後、SIGKILL までの猶予の予約が張られる")
    clock.advance(to: grace.deadline)

    XCTAssertEqual(try outcome(of: pending).ending, .exited(0))
    XCTAssertTrue(try isGone(pidIn: pidFile))
  }

  func testOutputWrittenAfterTheLeaderExitsIsReturned() throws {
    let result = try outcome(of: start(timed(spec("(sleep 0.2; echo late) & exit 0"))))

    XCTAssertEqual(result.ending, .exited(0))
    XCTAssertEqual(text(result.stdout), "late\n")
  }

  func testStoppedGrandchildWithRedirectedOutputFinishesItsCleanup() throws {
    let (ready, cleaned) = (scratch("ready"), scratch("cleaned"))
    let process = timed(
      spec(
        "(trap 'sleep 0.2; : > \"\(cleaned)\"; exit 0' TERM; : > '\(ready)'; \(exitOnSignal))"
          + " > /dev/null 2>&1; true"))
    let pending = start(process)
    awaitFile(ready, "前提: 孫が SIGTERM の trap を設定している")

    process.stop()

    XCTAssertEqual(try outcome(of: pending).ending, .stopped)
    XCTAssertTrue(FileManager.default.fileExists(atPath: cleaned))
  }

  func testStopAfterTheLeaderExitsKeepsItsEnding() throws {
    let ready = scratch("ready")
    let process = timed(spec("(: > '\(ready)'; exec sleep 30) & \(recordPID); \(exitOnSignal)"))
    let pending = start(process)
    _ = try awaitDrainGrace(ready: ready)

    process.stop()

    XCTAssertEqual(try outcome(of: pending).ending, .exited(0))
    XCTAssertTrue(try isGone(pidIn: pidFile))
  }

  func testEscapedGrandchildHoldingPipeDoesNotBlockReturn() throws {
    let ready = scratch("ready")
    let pending = start(timed(spec("\(escapedChild(ready)); \(exitOnSignal)")))
    defer { killProcess(pidIn: pidFile) }
    let drain = try awaitDrainGrace(ready: ready)

    clock.advance(to: drain.deadline)

    XCTAssertEqual(try outcome(of: pending).ending, .exited(0))
    XCTAssertTrue(
      try isAlive(pidIn: pidFile), "前提: 逃げた孫が pipe を握っていて EOF は来ていない（猶予で返った）")
  }

  func testMemberThatCannotBeKilledDoesNotBlockReturn() throws {
    let ready = scratch("ready")
    let pending = start(
      timed(
        spec("exec > /dev/null 2>&1; \(escapedParentOfUnkillable(ready)); \(exitOnSignal)")))
    defer { killProcess(pidIn: pidFile) }
    awaitFile(ready, "前提: 孫がグループから逃げている")
    let limit = try awaitLimit(expected: Self.elapsedLimit)

    touch(scratch("exit"))
    let grace = try awaitGrace(before: limit, "子が終わった後、SIGKILL までの猶予の予約が張られる")
    clock.advance(to: grace.deadline)
    let last = try XCTUnwrap(
      clock.awaitReservation(where: { $0.owner == runTimers.id && $0.id > grace.id }),
      "SIGKILL の後、諦めるまでの猶予の予約が張られる")
    clock.advance(to: last.deadline)

    XCTAssertEqual(try outcome(of: pending).ending, .exited(0))
    XCTAssertTrue(try isAlive(pidIn: ready), "前提: 回収されない子が、グループに残っている")
  }
}
