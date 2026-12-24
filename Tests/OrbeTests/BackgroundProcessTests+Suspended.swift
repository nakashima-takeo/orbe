import Darwin
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 一時停止した状態での起動。起動した側は、子が動き出す前に、番号を記録できる。
extension BackgroundProcessTests {
  private func status(of pid: pid_t) -> Int32? {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
    return Int32(info.pbi_status)
  }

  /// 動かすまで、子は何も実行しない。上限は、動かしてから数える。
  func testASuspendedChildRunsOnlyAfterItIsResumed() throws {
    let ran = scratch("ran")
    let process = timed(spec(": > '\(ran)'; exec sleep 30"))
    let pending = Pending()
    var group: pid_t?
    process.startSuspended(
      record: { number in
        ProcessGroupRecord(file: URL(fileURLWithPath: self.scratch("group-\(number)")))
      },
      onLaunch: { number in DispatchQueue.main.async { group = number } },
      { outcome in DispatchQueue.main.async { pending.outcome = outcome } })
    pumpMain(until: { group != nil }, "起動したことが届く")
    defer { process.stopSignalSync() }

    let number = try XCTUnwrap(group)
    XCTAssertEqual(status(of: number), SSTOP)
    awaitFile(scratch("group-\(number)"), "動き出す前に記録する")
    clock.advance(by: Self.elapsedLimit * 2)
    XCTAssertNil(pending.outcome)
    XCTAssertFalse(FileManager.default.fileExists(atPath: ran))

    process.resume()

    let deadline = clock.timerNow + Self.elapsedLimit
    let limit = try XCTUnwrap(
      clock.awaitReservation(where: { abs($0.deadline - deadline) < 0.001 }), "動き出してからの上限")
    awaitFile(ran, "子が動き出す")
    clock.advance(to: limit.deadline)
    XCTAssertEqual(try outcome(of: pending).ending, .limited(.elapsed))
  }
}
