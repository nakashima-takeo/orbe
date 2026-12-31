import Foundation
import XCTest

@testable import Orbe

final class TerminalWaitsTests: OrbeTestCase {
  private let clock = ManualClock()
  private lazy var waits = TerminalWaits(clock: clock.makeTimers().clock)
  private var settled = 0

  override func setUp() {
    super.setUp()
    waits.onSettle = { [unowned self] in settled += 1 }
  }

  func testAWaitIsSettledWhenItHasLastedTwoSeconds() {
    let since = Date()
    waits.update(1, since: since)
    XCTAssertFalse(waits.isSettled(1))
    clock.advance(by: 1)
    waits.update(1, since: since)
    XCTAssertEqual(clock.scheduled.count, 1, "同じ待ちでは、数え直さない")
    clock.advance(by: 1)
    XCTAssertTrue(waits.isSettled(1))
    XCTAssertEqual(settled, 1)
    waits.update(1, since: since)
    XCTAssertTrue(waits.isSettled(1))
    XCTAssertFalse(waits.isSettled(2))
  }

  func testASettledWaitStaysSettledUntilItEnds() {
    waits.update(1, since: Date() - 3)
    waits.update(1, since: Date())
    XCTAssertTrue(waits.isSettled(1), "同じ待ちの報告がもう一度届いても、数え直さない")
    XCTAssertEqual(clock.scheduled, [])
    waits.update(1, since: nil)
    waits.update(1, since: Date())
    XCTAssertFalse(waits.isSettled(1), "次の待ちは、数え直す")
  }

  func testAWaitThatEndsOrStartsAgainIsCountedFromItsNewStart() {
    waits.update(1, since: Date())
    waits.update(1, since: nil)
    XCTAssertEqual(clock.scheduled, [])
    clock.advance(by: 5)
    XCTAssertFalse(waits.isSettled(1))

    waits.update(1, since: Date())
    waits.update(1, since: Date() - 1)
    XCTAssertEqual(clock.scheduled.count, 1)
    clock.advance(by: 1)
    XCTAssertTrue(waits.isSettled(1), "始まってからの時間で数える")
    XCTAssertEqual(settled, 1)
  }

  func testAWaitThatStartedLongAgoIsSettledAtOnce() {
    waits.update(1, since: Date() - 3600)
    XCTAssertTrue(waits.isSettled(1))
    XCTAssertEqual(settled, 0, "呼び出した側が、この後に一覧を作る")
    XCTAssertEqual(clock.scheduled, [])
  }
}
