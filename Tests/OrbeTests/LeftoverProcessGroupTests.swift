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

  private func path(_ name: String) -> String {
    TestScratch.caseDir.appendingPathComponent(name).path
  }

  /// 環境変数 `RUN` を持つシェルで `script` を動かし、`ready` ができるまで待つ。猶予も時間の上限も切れない。
  private func launch(run: String, _ script: String, ready: String) -> Child {
    let output = BackgroundProcess.Capture(limit: 1 << 16, overflowStops: false)
    let child = Child(
      BackgroundProcess(
        .init(
          executable: "/bin/sh", arguments: ["-c", script], environment: ["RUN": run],
          directory: TestScratch.caseDir.path, stdin: nil, stdout: output, stderr: output),
        clock: ManualClock().makeTimers().clock))
    child.process.startSuspended(
      onLaunch: { record in
        DispatchQueue.main.async { child.record = record }
        child.process.resume()
      }, save: { $1() }, { outcome in DispatchQueue.main.async { child.outcome = outcome } })
    pumpMain(
      until: { child.record != nil && FileManager.default.fileExists(atPath: path(ready)) },
      "前提: 子が動いている")
    return child
  }

  /// 環境変数 `RUN` を持ち、テストが終わらせるまで動く子。
  private func launch(run: String, holding gate: CommandGate) -> Child {
    let ready = "ready-\(run)"
    return launch(
      run: run,
      "exec '\(HarnessTestSupport.fakeACPPath)' --dump-env '\(path(ready))' < '\(gate.path)'",
      ready: ready)
  }

  /// 裏で止め始める。`onSave` は、保存する記録が届くたびに、メインスレッドで呼ぶ。
  private func stop(
    _ groups: [LeftoverProcessGroup], killGrace: TimeInterval, clock: TimerClock = .uptime,
    onSave: @escaping ([ProcessGroupRecord: ProcessGroupRecord]) -> Void = { _ in },
    _ completion: @escaping (Set<ProcessGroupRecord>) -> Void = { _ in }
  ) {
    DispatchQueue.global().async {
      let remaining = try? LeftoverProcessGroup.stop(
        groups, killGrace: killGrace, clock: clock,
        save: { records in DispatchQueue.main.async { onSave(records) } })
      DispatchQueue.main.async { completion(remaining ?? []) }
    }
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
      let members = record.members.map {
        ProcessIdentity(pid: $0.pid, startedAt: $0.startedAt + offset)
      }
      return LeftoverProcessGroup(
        record: .init(number: record.number, members: Set(members)), marker: marker)
    }
    let other = try group(unrelated, startsAt: -1, marker: "RUN=other")
    let groups = [
      try group(byTime, startsAt: 0, marker: "RUN=other"),
      try group(byMarker, startsAt: -1, marker: "RUN=marker"), other,
    ]

    var remaining: Set<ProcessGroupRecord>?
    stop(groups, killGrace: 1) { remaining = $0 }
    pumpMain(until: { remaining != nil }, "止める処理が返らない")

    XCTAssertEqual(remaining, [other.record])
    for child in [byTime, byMarker] {
      pumpMain(until: { child.outcome != nil }, "証明できた子が残っている")
      XCTAssertEqual(child.outcome?.ending, .signaled(SIGTERM))
    }
    XCTAssertEqual(kill(other.record.number, 0), 0)
    XCTAssertNil(unrelated.outcome)
  }

  /// 止めている途中で止める側が消えても、保存した記録から、次に証明できること。シェルは SIGTERM を受けると、SIGTERM を無視する
  /// プロセスを残して終わる。残るのは macOS に付属するプログラムなので、環境変数からは証明できない。
  func testSavedRecordsProveAGroupWhoseProcessesWereReplacedWhileStopping() throws {
    let child = launch(
      run: "replaced",
      """
      trap '(trap "" TERM; exec /bin/sleep 120) & echo $! > "\(path("left"))"
        while [ ! -e "\(path("go"))" ]; do /bin/sleep 0.05; done; exit' TERM
      touch '\(path("ready"))'; while :; do /bin/sleep 0.05; done
      """, ready: "ready")
    let launched = try XCTUnwrap(child.record)
    defer { if child.outcome == nil { killpg(launched.number, SIGKILL) } }
    var saved = launched
    func left() -> pid_t? {
      (try? String(contentsOfFile: path("left"), encoding: .utf8))
        .flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    // 猶予が切れないので、シェルが終わった後も待ち続ける。これを、途中で消えた側とする。
    stop(
      [LeftoverProcessGroup(record: launched, marker: "RUN=other")], killGrace: 1,
      clock: ManualClock().makeTimers().clock,
      onSave: { saved = $0[launched] ?? saved })
    pumpMain(
      until: { left().map { pid in saved.members.contains { $0.pid == pid } } == true },
      "止め始めた後に生まれたプロセスが保存されない")
    FileManager.default.createFile(atPath: path("go"), contents: nil)
    pumpMain(until: { ProcessGroupRecord(leader: launched.number) == nil }, "前提: シェルが終わっている")

    stop([LeftoverProcessGroup(record: saved, marker: "RUN=other")], killGrace: 0.1)

    pumpMain(until: { child.outcome != nil }, "保存した記録から証明できず、残っている")
  }
}
