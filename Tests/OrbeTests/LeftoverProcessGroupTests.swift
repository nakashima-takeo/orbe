import Darwin
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 起動した側が消えて残ったプロセスグループのうち、自分が起動したと証明できるものだけを止めること。
///
/// 壊れると何が起きるか: 記録した番号を使い回した、無関係なプロセスを止める。止められたはずのプロセスが、前回の起動から動き続ける。
final class LeftoverProcessGroupTests: OrbeTestCase {
  private final class Child {
    let process: BackgroundProcess
    var record: ProcessGroupRecord?
    var outcome: BackgroundProcess.Outcome?

    init(_ process: BackgroundProcess) { self.process = process }
  }

  /// 環境変数 `RUN` を持ち、テストが終わらせるまで動く子。
  private func launch(run: String, holding gate: CommandGate) -> Child {
    let ready = TestScratch.caseDir.appendingPathComponent("ready-\(run)").path
    let output = BackgroundProcess.Capture(limit: 1 << 16, overflowStops: false)
    let child = Child(
      BackgroundProcess(
        .init(
          executable: "/bin/sh",
          arguments: [
            "-c", "exec '\(HarnessTestSupport.fakeACPPath)' --dump-env '\(ready)' < '\(gate.path)'",
          ], environment: ["RUN": run], directory: TestScratch.caseDir.path, stdin: nil,
          stdout: output, stderr: output)))
    child.process.startSuspended(
      onLaunch: { record in
        DispatchQueue.main.async { child.record = record }
        child.process.resume()
      }, { outcome in DispatchQueue.main.async { child.outcome = outcome } })
    pumpMain(
      until: { child.record != nil && FileManager.default.fileExists(atPath: ready) },
      "前提: 子が動いている")
    return child
  }

  func testOnlyGroupsProvenToBeOursAreStopped() throws {
    let gate = try CommandGate()
    let (byTime, byMarker, unrelated) = (
      launch(run: "time", holding: gate), launch(run: "marker", holding: gate),
      launch(run: "unrelated", holding: gate)
    )
    defer { for child in [byTime, byMarker, unrelated] { child.process.stop() } }
    func group(_ child: Child, startsAt offset: Int64, marker: String) throws
      -> LeftoverProcessGroup
    {
      let record = try XCTUnwrap(child.record)
      return LeftoverProcessGroup(
        record: .init(number: record.number, startedAt: record.startedAt + offset), marker: marker)
    }
    let other = try group(unrelated, startsAt: -1, marker: "RUN=other")
    let groups = [
      try group(byTime, startsAt: 0, marker: "RUN=other"),
      try group(byMarker, startsAt: -1, marker: "RUN=marker"), other,
    ]

    var remaining: Set<ProcessGroupRecord>?
    DispatchQueue.global().async {
      let result = LeftoverProcessGroup.stop(groups, killGrace: 1)
      DispatchQueue.main.async { remaining = result }
    }
    pumpMain(until: { remaining != nil }, "止める処理が返らない")

    XCTAssertEqual(remaining, [other.record])
    for child in [byTime, byMarker] {
      pumpMain(until: { child.outcome != nil }, "証明できた子が残っている")
      XCTAssertEqual(child.outcome?.ending, .signaled(SIGTERM))
    }
    XCTAssertEqual(kill(other.record.number, 0), 0)
    XCTAssertNil(unrelated.outcome)
  }
}
