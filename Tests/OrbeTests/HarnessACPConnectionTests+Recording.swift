import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 記録する方法を渡した接続では、AI のプロセスが、記録された後にだけ動き出し、記録が、リーダーを回収するまで更新され続けること。
extension HarnessACPConnectionTests {
  private static let drainGrace: TimeInterval = 10

  private struct Recorded {
    let process: HarnessProcess
    let record: ProcessGroupRecord
    let clock: ManualClock
    let hasExited = LockedBox(false)
  }

  private func path(_ name: String) -> String {
    TestScratch.caseDir.appendingPathComponent(name).path
  }

  private func exists(_ name: String) -> Bool {
    FileManager.default.fileExists(atPath: path(name))
  }

  private func record(in name: String) -> ProcessGroupRecord {
    ProcessGroupRecord(file: URL(fileURLWithPath: path(name)))
  }

  func testTheProcessRunsOnlyAfterItIsRecorded() throws {
    let environment = path("env.json")
    let recorded = LockedBox<[pid_t]>([])
    let ranBeforeRecording = LockedBox(false)
    let record = record(in: "group")
    let conn = try HarnessTestSupport.awaitResult {
      try await HarnessACPConnection.start(
        HarnessTestSupport.makeOptions(
          arguments: ["--dump-env", environment],
          processRecorder: HarnessProcessRecorder(
            environment: ["MARK": "run"], record: { _ in record },
            save: { group in
              ranBeforeRecording.set(
                !holds(for: 0.3) { !FileManager.default.fileExists(atPath: environment) })
              recorded.mutate { $0.append(group) }
            })),
        events: HarnessTestSupport.makeEvents())
    }
    defer { HarnessTestSupport.closeConnection(conn) }

    XCTAssertFalse(ranBeforeRecording.get())
    XCTAssertEqual(recorded.get(), [conn.process.pid])
    XCTAssertEqual(try HarnessTestSupport.readJSON(atPath: environment)["MARK"]?.stringValue, "run")
  }

  /// 一時停止したまま残ると、自分では終わらず、記録も無いので、誰も止められない。
  func testAProcessThatCannotBeRecordedIsStoppedWithoutRunning() throws {
    struct Full: Error {}
    let environment = path("env.json")
    for (name, record, failure) in [
      ("番号を保存できない", record(in: "group"), nil),
      ("記録を作れない", record(in: "missing/group"), ENOENT),
    ] {
      let recorded = LockedBox<pid_t?>(nil)

      XCTAssertThrowsError(
        try HarnessTestSupport.awaitResult {
          try await HarnessACPConnection.start(
            HarnessTestSupport.makeOptions(
              arguments: ["--dump-env", environment],
              processRecorder: HarnessProcessRecorder(
                environment: [:],
                record: {
                  recorded.set($0)
                  return record
                }, save: { _ in throw Full() })),
            events: HarnessTestSupport.makeEvents())
        }, name
      ) { error in
        let code: Int32? =
          if case HarnessACPError.spawnFailed(_, let code) = error { code } else { nil }
        XCTAssertEqual(code, failure, "\(name): \(error)")
      }

      XCTAssertTrue(HarnessTestSupport.waitForProcessExit(try XCTUnwrap(recorded.get())), name)
      XCTAssertFalse(exists("env.json"), name)
      XCTAssertFalse(record.exists, name)
    }
  }

  /// シェルの文 `script` を、記録して動かし、`ready` ができるまで待つ。
  private func startRecorded(_ script: String) throws -> Recorded {
    let clock = ManualClock()
    let run = Recorded(
      process: try HarnessProcess.launch(
        .init(
          executable: "/bin/sh", arguments: ["-c", script], cwd: TestScratch.caseDir.path,
          environment: nil, timing: .init(drainGrace: Self.drainGrace), isSuspended: true),
        queue: DispatchQueue(label: "test.harness.recording"), clock: clock.makeTimers().clock),
      record: record(in: "group"), clock: clock)
    run.process.start(onLine: { _ in }, onExit: { _ in run.hasExited.set(true) })
    try run.process.startRecording(in: run.record)
    run.process.resume()
    pumpMain(until: { exists("ready") }, "前提: 子が動いている")
    return run
  }

  /// `act` の後に記録が更新されるのを待つ。
  private func assertAdvances(
    _ run: Recorded, _ message: String, line: UInt = #line, after act: () -> Void
  ) {
    let before = mach_absolute_time()
    act()
    pumpMain(
      until: { run.record.time.map { $0 > before } == true }, "\(message)更新していない", line: line)
  }

  /// 更新が 1 つでも欠けると、その間に始まったプロセスだけが残ったときに、証明できない。
  func testTheRecordAdvancesUntilTheLeaderIsReapedAndIsThenRemoved() throws {
    let run = try startRecorded(
      """
      trap 'until [ -e go ]; do /bin/sleep 0.05; done; exit' TERM
      (trap '' TERM; : > ready; exec /bin/sleep 30) &
      while :; do /bin/sleep 0.05; done
      """)

    assertAdvances(run, "動いている間に") { run.clock.advance(by: 1) }
    let stopping = mach_absolute_time()
    run.process.terminateSignalSync(cause: .requested)
    XCTAssertGreaterThan(try XCTUnwrap(run.record.time), stopping, "SIGTERM を送る前に更新していない")
    assertAdvances(run, "止めている途中でリーダーが終わった後に") {
      FileManager.default.createFile(atPath: path("go"), contents: nil)
    }

    XCTAssertFalse(run.hasExited.get(), "前提: 残った子の出力が閉じるのを待っている")
    run.clock.advance(by: Self.drainGrace)
    pumpMain(until: { run.hasExited.get() }, "終わらない")
    XCTAssertFalse(run.record.exists)
  }

  /// CLI が、子を残して自分で終わる。
  func testTheRecordAdvancesAfterTheLeaderExitsByItself() throws {
    let run = try startRecorded(
      """
      (trap '' TERM; : > ready; exec /bin/sleep 30) &
      until [ -e go ]; do /bin/sleep 0.05; done
      """)

    assertAdvances(run, "リーダーが終わった後に") {
      FileManager.default.createFile(atPath: path("go"), contents: nil)
    }
    assertAdvances(run, "残った子の出力が閉じるのを待っている間に") { run.clock.advance(by: 1) }

    run.clock.advance(by: Self.drainGrace)
    pumpMain(until: { run.hasExited.get() }, "終わらない")
    XCTAssertFalse(run.record.exists)
  }
}
