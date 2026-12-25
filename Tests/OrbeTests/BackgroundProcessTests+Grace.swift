import OrbeTestSupport
import XCTest

@testable import Orbe

/// 実行ごとに渡す、終わらせるまでに待つ時間。出力が閉じるのを待つ間に、上限と停止が効くことを、手で進める時計の上で確かめる。
///
/// 壊れると何が起きるか。止めても、出力を待ち終えるまで返らず、アプリの終了に間に合わない。欠けた出力が、完全なものとして渡る。
extension BackgroundProcessTests {
  private static let grace = BackgroundProcess.Grace(drain: 10, kill: 5)

  /// グループから逃げて pipe を握り続ける子を起こす、シェルの文。子は、逃げた印を `ready` に置く。
  func escapedChild(_ ready: String) -> String {
    #"/usr/bin/perl -e 'use POSIX; POSIX::setsid(); open(my $f, ">", $ARGV[0]); close($f); "#
      + #"exec "sleep", "30";' "# + "'\(ready)' & \(recordPID)"
  }

  /// `escapedChild` と同じだが、逃げる子は、終わった自分の子を回収せずにグループへ残す。
  /// 残した子は、SIGKILL でも消えない。`ready` には、残した子の pid を書く。
  func escapedParentOfUnkillable(_ ready: String) -> String {
    #"/usr/bin/perl -e 'use POSIX; my $child = fork; if (!$child) { exit 0 } POSIX::setsid(); "#
      + #"open(my $f, ">", "$ARGV[0].tmp"); print $f $child; close($f); "#
      + #"rename("$ARGV[0].tmp", $ARGV[0]); exec "sleep", "30";' "#
      + "'\(ready)' & \(recordPID)"
  }

  private struct Draining {
    let process: BackgroundProcess
    let pending: Pending
    /// 出力が閉じるのを待つ予約。
    let drain: ManualClock.Reservation
  }

  /// `script` で起こした子を残してリーダーが終わり、出力が閉じるのを待ち始めた実行。子は、準備を終えた印を `ready` に置く。
  private func startDraining(
    _ script: String, ready: String, exitingAt elapsed: TimeInterval = 0
  ) throws -> Draining {
    var spec = spec("\(script); \(exitOnSignal)")
    spec.grace = Self.grace
    let process = timed(spec)
    let pending = start(process)
    awaitFile(ready, "前提: 子が準備を終えている")
    let limit = try awaitLimit(expected: Self.elapsedLimit)
    clock.advance(by: elapsed)
    touch(scratch("exit"))
    return Draining(
      process: process, pending: pending,
      drain: try reservation(after: limit, "リーダーが終わった後、出力が閉じるのを待つ予約が張られる"))
  }

  /// `previous` の後に張られる予約。
  private func reservation(
    after previous: ManualClock.Reservation, _ message: String, file: StaticString = #filePath,
    line: UInt = #line
  ) throws -> ManualClock.Reservation {
    try XCTUnwrap(
      clock.awaitReservation(where: { $0.owner == runTimers.id && $0.id > previous.id }), message,
      file: file, line: line)
  }

  /// 経過時間の上限は、出力が閉じるのを待つ時間にも効く。上限の直前に終わった実行でも、既定の猶予は待つ。
  func testTheElapsedLimitShortensTheDrainDownToTheDefaultGrace() throws {
    for (elapsed, expected) in [(0, 10), (25, 5), (29.5, 1)] as [(TimeInterval, TimeInterval)] {
      let ready = scratch("ready-\(elapsed)")
      let run = try startDraining(
        "(: > '\(ready)'; exec sleep 30) & \(recordPID)", ready: ready, exitingAt: elapsed)
      XCTAssertEqual(
        run.drain.deadline - clock.timerNow, expected, accuracy: 0.001, "\(elapsed)")

      clock.advance(to: run.drain.deadline)

      let outcome = try outcome(of: run.pending)
      XCTAssertEqual(outcome.ending, .exited(0))
      XCTAssertTrue(outcome.isOutputCutOff)
      // 次の実行が張る予約と混ざらないように、残った予約を済ませる。
      clock.advance(by: Self.grace.kill)
      try FileManager.default.removeItem(atPath: scratch("exit"))
    }
  }

  func testTheOutputUpToTheLeaderExitIsKeptApart() throws {
    let (ready, write) = (scratch("ready"), scratch("write"))
    let run = try startDraining(
      "(: > '\(ready)'; until [ -e '\(write)' ]; do sleep 0.02; done; echo late) & echo early",
      ready: ready)

    touch(write)

    let outcome = try outcome(of: run.pending)
    XCTAssertEqual(outcome.stdout.data, Data("early\nlate\n".utf8))
    XCTAssertEqual(
      outcome.leaderExit,
      .init(ending: .exited(0), stdout: .init(data: Data("early\n".utf8))))
  }

  /// 動いているコマンドを止めた後は、pipe を握り続ける孫がいても、出力が閉じるのを待たずに返る。
  func testStopOfARunningCommandDoesNotStartTheDrain() throws {
    let ready = scratch("ready")
    var spec = spec("\(escapedChild(ready)); \(exitOnSignal)")
    spec.grace = Self.grace
    let process = timed(spec)
    let pending = start(process)
    defer { killProcess(pidIn: pidFile) }
    awaitFile(ready, "前提: 孫がグループから逃げている")
    awaitFile(pidFile, "前提: 孫の pid が書かれている")

    process.stop()

    let outcome = try outcome(of: pending)
    XCTAssertEqual(outcome.ending, .stopped)
    XCTAssertFalse(outcome.isOutputCutOff)
    XCTAssertTrue(try isAlive(pidIn: pidFile), "前提: 逃げた孫が pipe を握っていて EOF は来ていない")
  }

  /// 出力が閉じるのを待っている間に止めると、pipe を握り続ける孫がいても、時計を進めずに返る。
  func testStopEndsTheDrain() throws {
    let ready = scratch("ready")
    let run = try startDraining(escapedChild(ready), ready: ready)
    defer { killProcess(pidIn: pidFile) }

    run.process.stop()

    let outcome = try outcome(of: run.pending)
    XCTAssertEqual(outcome.ending, .exited(0))
    XCTAssertTrue(outcome.isOutputCutOff)
    XCTAssertTrue(try isAlive(pidIn: pidFile), "前提: 逃げた孫が pipe を握っていて EOF は来ていない")
  }

  /// 止めてから返るまでは、SIGKILL でも消えない孫がいても、SIGKILL までの猶予と、その後の 1 秒に収まる。
  func testStopInTheDrainIsBoundedByTheKillGrace() throws {
    let ready = scratch("ready")
    let run = try startDraining(escapedParentOfUnkillable(ready), ready: ready)
    defer { killProcess(pidIn: pidFile) }
    let stopped = clock.timerNow

    run.process.stop()
    let grace = try reservation(after: run.drain, "止めた後、SIGKILL までの猶予の予約が張られる")
    clock.advance(to: grace.deadline)
    let last = try reservation(after: grace, "SIGKILL の後、諦めるまでの猶予の予約が張られる")
    clock.advance(to: last.deadline)

    XCTAssertEqual(try outcome(of: run.pending).ending, .exited(0))
    XCTAssertEqual(grace.deadline - stopped, Self.grace.kill, accuracy: 0.001)
    XCTAssertEqual(last.deadline - stopped, Self.grace.kill + 1, accuracy: 0.001)
    XCTAssertTrue(clock.isScheduled(run.drain), "前提: 出力を待つ期限は、まだ来ていない")
  }
}
