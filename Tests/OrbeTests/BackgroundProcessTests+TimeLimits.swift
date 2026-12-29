import OrbeTestSupport
import XCTest

@testable import Orbe

extension BackgroundProcessTests {
  func awaitLimit(
    expected: TimeInterval, file: StaticString = #filePath, line: UInt = #line
  ) throws -> ManualClock.Reservation {
    let limit = try XCTUnwrap(
      clock.awaitReservation(where: { $0.owner == runTimers.id }), "前提: 上限の予約が張られる",
      file: file, line: line)
    XCTAssertEqual(
      limit.deadline - clock.timerNow, expected, accuracy: 0.001,
      "上限の予約の期限は、実行の開始から、渡した上限の後にある", file: file, line: line)
    return limit
  }

  func awaitGrace(
    before limit: ManualClock.Reservation, _ message: String, file: StaticString = #filePath,
    line: UInt = #line
  ) throws -> ManualClock.Reservation {
    try XCTUnwrap(
      clock.awaitReservation(where: {
        $0.owner == runTimers.id && $0.id > limit.id && $0.deadline < limit.deadline
      }), message, file: file, line: line)
  }

  func testElapsedLimitStopsTheRun() throws {
    let pending = start(timed(spec("sleep 30")))
    let limit = try awaitLimit(expected: Self.elapsedLimit)

    clock.advance(to: limit.deadline)
    XCTAssertFalse(clock.isScheduled(limit), "時刻を期限まで進めると、上限の予約は、進めた呼び出しの中で走る")
    XCTAssertEqual(try outcome(of: pending).ending, .limited(.elapsed))
  }

  func testElapsedLimitStopsEvenWhileOutputFlows() throws {
    let go = scratch("go")
    let flowed = scratch("flowed")
    let pending = start(
      timed(
        spec(
          "while [ ! -e '\(go)' ] && [ -d '\(TestScratch.caseDir.path)' ]; do sleep 0.05; done;"
            + " head -c 200000 /dev/zero; : > '\(flowed)'; exec sleep 30")))
    let limit = try awaitLimit(expected: Self.elapsedLimit)

    clock.advance(by: Self.elapsedLimit / 2)
    touch(go)
    awaitFile(flowed, "前提: 時刻を進めた後に、子の出力が届く")
    XCTAssertTrue(clock.isScheduled(limit), "出力が届いても、上限の予約は張り直されない")
    clock.advance(to: limit.deadline)

    XCTAssertEqual(try outcome(of: pending).ending, .limited(.elapsed))
  }

  func testIdleLimitCountsFromTheLastOutput() throws {
    let go = scratch("go")
    var spec = spec(
      "while [ ! -e '\(go)' ] && [ -d '\(TestScratch.caseDir.path)' ]; do sleep 0.05; done;"
        + " echo x; exec sleep 30", elapsed: 1000)
    spec.idleLimit = 60
    let pending = start(timed(spec))
    let first = try XCTUnwrap(
      clock.awaitReservation(where: {
        $0.owner == runTimers.id && $0.deadline < clock.timerNow + 1000
      }),
      "前提: 無出力の上限の予約が張られる")
    clock.advance(by: 40)
    let readings = clock.readings
    touch(go)
    pumpMain(until: { clock.readings > readings }, "前提: 時刻を進めた後に、子の出力が届く")

    clock.advance(by: 59)
    XCTAssertFalse(clock.isScheduled(first), "前提: 始めの期限は過ぎている")
    XCTAssertEqual(clock.scheduled.count, 2, "打ち切らずに、最後の出力から数え直した予約と、経過時間の予約が残る")
    clock.advance(by: 1)

    XCTAssertEqual(try outcome(of: pending).ending, .limited(.idle))
  }
}
