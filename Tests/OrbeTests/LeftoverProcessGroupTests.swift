import Darwin
import OrbeTestSupport
import XCTest

@testable import Orbe

func reapIfExited(_ child: pid_t) -> Bool {
  waitpid(child, nil, WNOHANG) != 0
}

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

  private func launch(run: String, holding gate: CommandGate) -> Child {
    let ready = "ready-\(run)"
    return launch(
      run: run,
      "exec '\(HarnessTestSupport.fakeACPPath)' --dump-env '\(path(ready))' < '\(gate.path)'",
      ready: ready)
  }

  private func group(
    _ child: Child, marker: String = "RUN=other", contents: String?
  ) throws -> LeftoverProcessGroup {
    let number = try XCTUnwrap(child.number)
    let record = ProcessGroupRecord(file: URL(fileURLWithPath: path("record-\(number)")))
    try contents?.write(to: record.file, atomically: false, encoding: .utf8)
    return LeftoverProcessGroup(number: number, record: record, marker: marker)
  }

  private func stop(
    _ groups: [LeftoverProcessGroup], killGrace: TimeInterval, clock: TimerClock = .uptime,
    _ completion: @escaping (Set<LeftoverProcessGroup>) -> Void = { _ in }
  ) {
    DispatchQueue.global().async {
      let remaining = LeftoverProcessGroup.stop(groups, killGrace: killGrace, clock: clock)
      DispatchQueue.main.async { completion(remaining) }
    }
  }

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

  func testAProcessWhoseNameIsNotUTF8IsProvenByItsEnvironment() throws {
    let gate = try CommandGate()
    let rename = #"%ENV = (RUN => $ENV{RUN}); exec { shift } "\xff", @ARGV"#
    let child = launch(
      run: "renamed",
      """
      exec /usr/bin/perl -e '\(rename)' '\(HarnessTestSupport.fakeACPPath)' \
        --dump-env '\(path("ready"))' < '\(gate.path)'
      """, ready: "ready")
    defer { child.process.stop() }

    var remaining: Set<LeftoverProcessGroup>?
    stop([try group(child, marker: "RUN=renamed", contents: "")], killGrace: 1) { remaining = $0 }
    pumpMain(until: { remaining != nil }, "止める処理が返らない")

    XCTAssertEqual(remaining, [], "先頭の環境変数にある印から証明できず、残っている")
    pumpMain(until: { child.outcome != nil }, "証明できた子が残っている")
    XCTAssertEqual(child.outcome?.ending, .signaled(SIGTERM))
  }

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

    stop([first], killGrace: 1, clock: ManualClock().makeTimers().clock)
    pumpMain(
      until: { FileManager.default.fileExists(atPath: path("left")) }, "前提: 止め始めた後に、子が増えている")
    let left = mach_absolute_time()
    pumpMain(until: { first.record.time.map { $0 > left } == true }, "止めている間に更新していない")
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
