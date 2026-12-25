import Darwin
import OrbeTestSupport
import XCTest

@testable import Orbe

/// テストが起動した子が終わっていれば、回収して true を返す。`BackgroundProcess` が先に回収していても true。
///
/// 起動した側が本当に消えたときは、終わった先頭のプロセスはグループに残らない。回収しないと、先頭のプロセスがグループに残って証明に使われ、残った子だけから
/// 証明できることを確かめられない。
func reapIfExited(_ child: pid_t) -> Bool {
  waitpid(child, nil, WNOHANG) != 0
}

/// 起動した側が消えて残ったプロセスグループのうち、自分が起動したと証明できるものだけを止めること。
///
/// 壊れると何が起きるか: 記録した番号を使い回した、無関係なプロセスを止める。止められたはずのプロセスが、前回の起動から動き続ける。
final class LeftoverProcessGroupTests: OrbeTestCase {
  private final class Child {
    let process: BackgroundProcess
    let launchedAt = mach_absolute_time()
    var number: pid_t?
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
          directory: TestScratch.caseDir.path, stdin: nil, elapsedLimit: 60, stdout: output,
          stderr: output),
        clock: ManualClock().makeTimers().clock))
    child.process.startSuspended(
      record: { [file = path("launched-\(run)")] _ in
        ProcessGroupRecord(file: URL(fileURLWithPath: file))
      },
      onLaunch: { number in
        DispatchQueue.main.async { child.number = number }
        child.process.resume()
      }, { outcome in DispatchQueue.main.async { child.outcome = outcome } })
    pumpMain(
      until: { child.number != nil && FileManager.default.fileExists(atPath: path(ready)) },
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

  /// `child` のグループと、`contents` を書いた記録。`contents` が nil なら、ファイルを作らない。
  private func group(
    _ child: Child, marker: String = "RUN=other", contents: String?
  ) throws -> LeftoverProcessGroup {
    let number = try XCTUnwrap(child.number)
    let record = ProcessGroupRecord(file: URL(fileURLWithPath: path("record-\(number)")))
    try contents?.write(to: record.file, atomically: false, encoding: .utf8)
    return LeftoverProcessGroup(number: number, record: record, marker: marker)
  }

  /// 裏で止め始める。
  private func stop(
    _ groups: [LeftoverProcessGroup], killGrace: TimeInterval, clock: TimerClock = .uptime,
    _ completion: @escaping (Set<LeftoverProcessGroup>) -> Void = { _ in }
  ) {
    DispatchQueue.global().async {
      let remaining = LeftoverProcessGroup.stop(groups, killGrace: killGrace, clock: clock)
      DispatchQueue.main.async { completion(remaining) }
    }
  }

  /// 番号を使い回したグループのプロセスは、記録した時刻より後に始まっている。記録を読めないときは、何も証明しない。
  /// 起動した側が片付け終えて、記録を消したグループは、番号を無関係なプロセスが使っていても、残っているとはみなさない。
  func testOnlyGroupsProvenToBeOursAreStopped() throws {
    let gate = try CommandGate()
    let children = Dictionary(
      uniqueKeysWithValues: ["time", "marker", "reused", "rebooted", "broken", "ended"].map {
        ($0, launch(run: $0, holding: gate))
      })
    defer { for child in children.values { child.process.stop() } }
    let written = try String(contentsOfFile: path("launched-time"), encoding: .utf8)
    let session = try XCTUnwrap(written.split(separator: " ").first)
    func contents(_ session: some StringProtocol, _ time: UInt64) -> String {
      "\(session) \(String(format: "%016llx", time))"
    }
    func child(_ name: String) throws -> Child { try XCTUnwrap(children[name]) }
    let now = mach_absolute_time()
    let ours = [
      try group(child("time"), contents: contents(session, now)),
      try group(
        child("marker"), marker: "RUN=marker",
        contents: contents(session, child("marker").launchedAt)),
    ]
    let ended = try group(child("ended"), marker: "RUN=ended", contents: nil)
    let others = [
      try group(child("reused"), contents: contents(session, child("reused").launchedAt)),
      try group(child("rebooted"), contents: contents(UUID().uuidString, now)),
      try group(child("broken"), contents: contents(session, now) + "0"),
    ]

    var remaining: Set<LeftoverProcessGroup>?
    stop(ours + others + [ended], killGrace: 1) { remaining = $0 }
    pumpMain(until: { remaining != nil }, "止める処理が返らない")

    XCTAssertEqual(remaining, Set(others))
    for name in ["time", "marker"] {
      let child = try child(name)
      pumpMain(until: { child.outcome != nil }, "証明できた子が残っている")
      XCTAssertEqual(child.outcome?.ending, .signaled(SIGTERM), name)
    }
    for other in others + [ended] { XCTAssertEqual(kill(other.number, 0), 0) }
  }

  /// 止めている途中で止める側が消えても、記録から、次に証明できること。シェルは SIGTERM を受けると、SIGTERM を無視するプロセスを残して
  /// 終わる。残るのは macOS に付属するプログラムなので、環境変数からは証明できない。
  func testAGroupWhoseProcessesWereReplacedWhileStoppingIsStillProven() throws {
    let child = launch(
      run: "replaced",
      """
      trap '(trap "" TERM; exec /bin/sleep 120) & echo $! > "\(path("left"))"
        while [ ! -e "\(path("go"))" ]; do /bin/sleep 0.05; done; exit' TERM
      touch '\(path("ready"))'; while :; do /bin/sleep 0.05; done
      """, ready: "ready")
    let launched = try String(contentsOfFile: path("launched-replaced"), encoding: .utf8)
    let first = try group(child, contents: launched)
    defer { if child.outcome == nil { killpg(first.number, SIGKILL) } }

    // 猶予が切れないので、シェルが終わった後も待ち続ける。
    stop([first], killGrace: 1, clock: ManualClock().makeTimers().clock)
    pumpMain(
      until: { FileManager.default.fileExists(atPath: path("left")) }, "前提: 止め始めた後に、子が増えている")
    let left = mach_absolute_time()
    pumpMain(until: { first.record.time.map { $0 > left } == true }, "止めている間に更新していない")
    // 止める側は、ここで消えたものとする。この後の更新は、次に止める側の証明に使わない。
    let interrupted = ProcessGroupRecord(file: URL(fileURLWithPath: path("interrupted")))
    try FileManager.default.copyItem(at: first.record.file, to: interrupted.file)
    FileManager.default.createFile(atPath: path("go"), contents: nil)
    pumpMain(until: { reapIfExited(first.number) }, "前提: シェルが終わっている")

    stop(
      [LeftoverProcessGroup(number: first.number, record: interrupted, marker: "RUN=other")],
      killGrace: 0.1)

    pumpMain(until: { child.outcome != nil }, "記録から証明できず、残っている")
  }
}
