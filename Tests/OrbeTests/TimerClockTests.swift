import XCTest

@testable import Orbe

final class TimerClockTests: OrbeTestCase {
  private let queue = DispatchQueue(label: "dev.orbe.tests.timer-clock")
  private let onQueue = DispatchSpecificKey<Bool>()

  private final class Record: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: (at: TimerClock.Instant, onQueue: Bool)?
    func set(at: TimerClock.Instant, onQueue: Bool) { lock.withLock { stored = (at, onQueue) } }
    var value: (at: TimerClock.Instant, onQueue: Bool)? { lock.withLock { stored } }
  }

  func testAReservationRunsOnItsQueueAtItsDeadlineEvenWhenItsCancelIsDropped() throws {
    for clock in [TimerClock.uptime, .continuous] { try assertAReservationRuns(on: clock) }
  }

  private func assertAReservationRuns(on clock: TimerClock) throws {
    queue.setSpecific(key: onQueue, value: true)
    let record = Record()
    let fired = expectation(description: "fire")
    let scheduledAt = clock.now()
    _ = clock.schedule(scheduledAt + 0.05, queue) { [clock, onQueue] in
      record.set(at: clock.now(), onQueue: DispatchQueue.getSpecific(key: onQueue) == true)
      fired.fulfill()
    }
    wait(for: [fired], timeout: 5)

    let run = try XCTUnwrap(record.value)
    XCTAssertTrue(run.onQueue, "渡したキューの上で走る")
    XCTAssertGreaterThanOrEqual(run.at - scheduledAt, 0.04, "期限まで待ち、時計の時刻もその分進む")
  }

  func testACancelledReservationDoesNotRun() throws {
    for clock in [TimerClock.uptime, .continuous] {
      assertACancelledReservationDoesNotRun(on: clock)
    }
  }

  private func assertACancelledReservationDoesNotRun(on clock: TimerClock) {
    let cancelled = Record()
    queue.sync {
      let cancel = clock.schedule(clock.now() + 0.01, queue) { [clock] in
        cancelled.set(at: clock.now(), onQueue: true)
      }
      cancel()
    }
    let marker = expectation(description: "marker")
    _ = clock.schedule(clock.now() + 0.2, queue) { marker.fulfill() }
    wait(for: [marker], timeout: 5)

    XCTAssertNil(
      cancelled.value,
      "取り消した予約は走らない。目印の予約が走ることは、testAReservationRunsOnItsQueueAtItsDeadlineEvenWhenItsCancelIsDropped"
        + " が確かめる。予約が走らなくなったら、この確認は目印を待てずに落ちる")
  }
}
