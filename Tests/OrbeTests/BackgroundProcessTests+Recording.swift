import OrbeTestSupport
import XCTest

@testable import Orbe

/// 一時停止した状態で起動した子の、プロセスの保存。起動した側が途中で消えても、保存した記録から、残ったプロセスを証明できる。
extension BackgroundProcessTests {
  private final class Recorded {
    let process: BackgroundProcess
    let pending = Pending()
    var saves: [ProcessGroupRecord] = []
    /// 保存を終えたことにして、続きへ進める。nil なら、保存はすぐに終わる。
    var held: (() -> Void)?

    init(_ process: BackgroundProcess) { self.process = process }
  }

  private func startRecorded(_ script: String, isHeld: Bool = false) -> Recorded {
    let run = Recorded(timed(spec(script)))
    run.process.startSuspended(
      onLaunch: { _ in run.process.resume() },
      save: { record, proceed in
        DispatchQueue.main.async {
          run.saves.append(record)
          if isHeld { run.held = proceed } else { proceed() }
        }
      }, { outcome in DispatchQueue.main.async { run.pending.outcome = outcome } })
    return run
  }

  private func passKillGrace() throws {
    let kill = try XCTUnwrap(
      clock.awaitReservation(where: { $0.owner == runTimers.id }), "SIGKILL の予約が張られる")
    clock.advance(to: kill.deadline)
  }

  /// 保存を待つ間も、止める呼び出しは返る。main で保存するので、返らないと、互いに待ち合って止まる。
  func testTheGroupIsSignalledOnlyAfterItsProcessesAreSaved() throws {
    let ready = scratch("ready")
    let run = startRecorded(
      "(trap '' TERM; : > '\(ready)'; exec sleep 30) & \(recordPID); wait", isHeld: true)
    for file in [ready, pidFile] { awaitFile(file, "前提: 子が準備を終えている") }
    let child = try pid(in: pidFile)

    run.process.stopSignalSync()

    pumpMain(until: { !run.saves.isEmpty }, "保存が要求される")
    XCTAssertTrue(run.saves[0].members.contains { $0.pid == child })
    XCTAssertEqual(clock.scheduled, [], "保存を待たずに止め始めている")
    try XCTUnwrap(run.held)()
    try passKillGrace()
    XCTAssertEqual(try outcome(of: run.pending).ending, .stopped)
    XCTAssertEqual(run.saves.count, 1)
  }

  func testAProcessThatAppearsWhileStoppingIsSaved() throws {
    let (ready, late) = (scratch("ready"), scratch("late"))
    let run = startRecorded(
      "trap '/bin/sleep 30 & echo $! > \"\(late).tmp\"; mv \"\(late).tmp\" \"\(late)\"' TERM; "
        + ": > '\(ready)'; while :; do /bin/sleep 0.05; done")
    awaitFile(ready, "前提: シェルが準備を終えている")

    run.process.stop()

    awaitFile(late, "前提: 止め始めた後に、子が増えている")
    let child = try pid(in: late)
    pumpMain(
      until: { run.saves.last?.members.contains { $0.pid == child } == true }, "増えた子が保存される")
    try passKillGrace()
    XCTAssertEqual(try outcome(of: run.pending).ending, .stopped)
  }

  /// 保存は、ディスクへの書き込みを待つ。コマンドのたびに増えると、短いコマンドが遅くなる。
  func testACommandWithoutChildrenIsNotSavedAgain() throws {
    let ended = startRecorded("true")
    XCTAssertEqual(try outcome(of: ended.pending).ending, .exited(0))

    let ready = scratch("ready")
    let stopped = startRecorded(": > '\(ready)'; exec sleep 30")
    awaitFile(ready, "前提: 子が起動している")
    stopped.process.stop()
    XCTAssertEqual(try outcome(of: stopped.pending).ending, .stopped)

    XCTAssertEqual(ended.saves + stopped.saves, [])
  }
}
