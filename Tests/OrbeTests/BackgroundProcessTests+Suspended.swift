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
    var group: ProcessGroupRecord?
    process.startSuspended(
      onLaunch: { record in DispatchQueue.main.async { group = record } }, save: { $1() },
      { outcome in DispatchQueue.main.async { pending.outcome = outcome } })
    pumpMain(until: { group != nil }, "起動したことが届く")
    defer { process.stopSignalSync() }

    XCTAssertEqual(status(of: try XCTUnwrap(group).number), SSTOP)
    clock.advance(by: Self.elapsedLimit * 2)
    XCTAssertNil(pending.outcome)
    XCTAssertFalse(FileManager.default.fileExists(atPath: ran))

    process.resume()

    let limit = try awaitLimit(expected: Self.elapsedLimit)
    awaitFile(ran, "子が動き出す")
    clock.advance(to: limit.deadline)
    XCTAssertEqual(try outcome(of: pending).ending, .limited(.elapsed))
  }
}
