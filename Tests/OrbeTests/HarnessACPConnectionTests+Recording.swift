import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 記録する方法を渡した接続では、AI のプロセスが、その番号が保存された後にだけ動き出すこと。
extension HarnessACPConnectionTests {
  func testTheProcessRunsOnlyAfterItIsRecorded() throws {
    let environment = TestScratch.caseDir.appendingPathComponent("env.json").path
    let hasRun = { FileManager.default.fileExists(atPath: environment) }
    let recorded = LockedBox<[ProcessGroupRecord]>([])
    let ranBeforeRecording = LockedBox(false)
    let conn = try HarnessTestSupport.awaitResult {
      try await HarnessACPConnection.start(
        HarnessTestSupport.makeOptions(
          arguments: ["--dump-env", environment],
          processRecorder: HarnessProcessRecorder(environment: ["MARK": "run"]) { group in
            usleep(300_000)
            ranBeforeRecording.set(hasRun())
            recorded.mutate { $0.append(group) }
          }),
        events: HarnessTestSupport.makeEvents())
    }
    defer { HarnessTestSupport.closeConnection(conn) }

    XCTAssertFalse(ranBeforeRecording.get())
    XCTAssertEqual(recorded.get().map(\.number), [conn.process.pid])
    XCTAssertEqual(try HarnessTestSupport.readJSON(atPath: environment)["MARK"]?.stringValue, "run")
  }

  /// 一時停止しているプロセスは SIGTERM では終わらないので、残ると誰も止められない。
  func testAProcessThatCannotBeRecordedIsStoppedWithoutRunning() throws {
    struct Full: Error {}
    let environment = TestScratch.caseDir.appendingPathComponent("env.json").path
    let recorded = LockedBox<pid_t?>(nil)

    XCTAssertThrowsError(
      try HarnessTestSupport.awaitResult {
        try await HarnessACPConnection.start(
          HarnessTestSupport.makeOptions(
            arguments: ["--dump-env", environment],
            processRecorder: HarnessProcessRecorder(environment: [:]) { group in
              recorded.set(group.number)
              throw Full()
            }),
          events: HarnessTestSupport.makeEvents())
      }
    ) { XCTAssertTrue($0 is Full) }

    XCTAssertTrue(HarnessTestSupport.waitForProcessExit(try XCTUnwrap(recorded.get())))
    XCTAssertFalse(FileManager.default.fileExists(atPath: environment))
  }
}
