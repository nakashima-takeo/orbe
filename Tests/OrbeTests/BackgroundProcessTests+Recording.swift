import Darwin
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 一時停止した状態で起動した子の、グループの記録。起動した側が途中で消えても、記録した時刻までに始まったプロセスから、グループを証明できる。
extension BackgroundProcessTests {
  private struct Recorded {
    let process: BackgroundProcess
    let record: ProcessGroupRecord
    let pending: Pending
  }

  /// 起動して動かし、`ready` ができるまで待つ。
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

  /// 更新が 1 つでも欠けると、その間に始まったプロセスだけが残ったときに、証明できない。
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

  /// 子を残してすぐに終わるコマンドでは、定期の更新が一度も来ないうちに、先頭のプロセスが終わる。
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

  /// 記録の無いコマンドが動くと、起動した側が消えた後に、残ったプロセスを止められない。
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
