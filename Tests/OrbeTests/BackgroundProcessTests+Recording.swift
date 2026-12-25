import Darwin
import OrbeTestSupport
import XCTest

@testable import Orbe

extension BackgroundProcessTests {
  private struct Recorded {
    let process: BackgroundProcess
    let record: ProcessGroupRecord
    let pending: Pending
  }

  private func startRecorded(_ script: String, ready: String) -> Recorded {
    let run = Recorded(
      process: timed(spec(script)),
      record: ProcessGroupRecord(file: URL(fileURLWithPath: scratch("group"))),
      pending: Pending())
    run.process.startSuspended(
      record: { _ in run.record }, onLaunch: { _ in run.process.resume() },
      { outcome in DispatchQueue.main.async { run.pending.outcome = outcome } })
    awaitFile(ready, "前提: 子が準備を終えている")
    return run
  }

  func testTheRecordAdvancesUntilTheCommandEndsAndIsThenRemoved() throws {
    let ready = scratch("ready")
    let run = startRecorded(
      "trap '' TERM; : > '\(ready)'; while :; do /bin/sleep 0.05; done", ready: ready)
    XCTAssertNotNil(run.record.time)

    let running = mach_absolute_time()
    XCTAssertLessThan(try XCTUnwrap(run.record.time), running)
    clock.advance(by: 1)
    XCTAssertGreaterThan(try XCTUnwrap(run.record.time), running, "動いている間に更新していない")

    let stopping = mach_absolute_time()
    run.process.stopSignalSync()
    XCTAssertGreaterThan(try XCTUnwrap(run.record.time), stopping, "SIGTERM を送る前に更新していない")

    clock.advance(by: BackgroundProcess.Grace().kill)
    XCTAssertEqual(try outcome(of: run.pending).ending, .stopped)
    XCTAssertFalse(FileManager.default.fileExists(atPath: run.record.file.path))
  }

  func testTheRecordAdvancesAfterTheLeaderExits() throws {
    let (ready, go) = (scratch("ready"), scratch("go"))
    let run = startRecorded(
      "(trap '' TERM; : > '\(ready)'; exec /bin/sleep 30) & until [ -e '\(go)' ]; do /bin/sleep 0.05; done",
      ready: ready)
    let exiting = mach_absolute_time()

    touch(go)

    pumpMain(until: { run.record.time.map { $0 > exiting } == true }, "先頭のプロセスが終わった後に更新していない")

    run.process.stopSignalSync()
    let stopping = mach_absolute_time()
    pumpMain(until: { run.record.time.map { $0 > stopping } == true }, "止めている間に更新していない")

    clock.advance(by: BackgroundProcess.Grace().kill)
    XCTAssertEqual(try outcome(of: run.pending).ending, .exited(0))
  }

  func testACommandWhoseRecordCannotBeCreatedNeverRuns() throws {
    let ran = scratch("ran")
    let process = timed(spec(": > '\(ran)'"))
    let pending = Pending()
    process.startSuspended(
      record: { _ in ProcessGroupRecord(file: URL(fileURLWithPath: self.scratch("missing/group")))
      },
      onLaunch: { _ in process.resume() },
      { outcome in DispatchQueue.main.async { pending.outcome = outcome } })

    XCTAssertEqual(try outcome(of: pending).ending, .launchFailed(ENOENT))
    XCTAssertFalse(FileManager.default.fileExists(atPath: ran))
  }
}
