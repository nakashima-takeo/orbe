import XCTest

@testable import Orbe

final class WaitClockTests: OrbeTestCase {
  private let clock = WaitClock.wall

  func testSemaphoreSleepWakesAtTheDeadlineAndOnTheSignal() {
    let semaphore = DispatchSemaphore(value: 0)
    let started = clock.now()
    XCTAssertFalse(clock.sleep(on: semaphore, until: started + 0.05), "期限で起きる")
    XCTAssertGreaterThanOrEqual(clock.now() - started, 0.04, "期限まで待ち、時計の時刻もその分進む")

    DispatchQueue.global().async { semaphore.signal() }
    XCTAssertTrue(clock.sleep(on: semaphore, until: clock.now() + 60), "合図で起きる")

    DispatchQueue.global().async { semaphore.signal() }
    XCTAssertTrue(clock.sleep(on: semaphore, until: nil), "期限なしでも、合図で起きる")
  }

  func testAPassedDeadlineStillTakesAPendingSignal() {
    let semaphore = DispatchSemaphore(value: 0)
    let passed = clock.now()
    semaphore.signal()
    XCTAssertTrue(clock.sleep(on: semaphore, until: passed), "届いている合図を優先する")
    XCTAssertFalse(clock.sleep(on: semaphore, until: passed), "合図を受け取ったので、次は期限切れ")
  }

  func testConditionSleepWakesAtTheDeadlineAndOnTheBroadcast() {
    let condition = NSCondition()
    condition.lock()
    defer { condition.unlock() }
    let started = clock.now()
    XCTAssertFalse(clock.sleep(on: condition, until: started + 0.05), "期限で起きる")
    XCTAssertGreaterThanOrEqual(clock.now() - started, 0.04, "期限まで待ち、時計の時刻もその分進む")

    let flag = Flag()
    DispatchQueue.global().async {
      condition.lock()
      flag.raise()
      condition.broadcast()
      condition.unlock()
    }
    while !flag.isRaised {
      XCTAssertTrue(clock.sleep(on: condition, until: clock.now() + 60), "合図で起きる")
    }
  }

  private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var raised = false
    func raise() { lock.withLock { raised = true } }
    var isRaised: Bool { lock.withLock { raised } }
  }
}
