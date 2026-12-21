import OrbeTestSupport
import XCTest

@testable import Orbe

/// 終了処理の同期の安全網から呼ぶ停止。起こす前なら起こさず、起こした後なら SIGTERM を送り終えてから返る。
extension BackgroundProcessTests {
  func testStopSignalSyncBeforeRunNeverLaunches() throws {
    let marker = scratch("launched")
    let process = BackgroundProcess(spec(": > '\(marker)'"))
    process.stopSignalSync()

    XCTAssertEqual(try outcome(of: start(process)).ending, .stopped)
    XCTAssertFalse(FileManager.default.fileExists(atPath: marker))
  }

  func testStopSignalSyncEndsTheRun() throws {
    let ready = scratch("ready")
    let process = BackgroundProcess(spec(": > '\(ready)'; exec sleep 30"))
    let pending = start(process)
    pumpMain(
      until: { FileManager.default.fileExists(atPath: ready) }, "前提: 子が起動している")

    process.stopSignalSync()

    XCTAssertEqual(try outcome(of: pending).ending, .stopped)
  }
}
