import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class HandshakeFailuresTests: OrbeTestCase {
  private let clock = ManualClock()
  private lazy var timers = clock.makeTimers().clock
  private let id = Data([1])
  private var failures = HandshakeFailures()

  private func fail(_ outcome: RemoteChannel.HandshakeOutcome, count: Int, every: TimeInterval) {
    for _ in 0..<count {
      _ = failures.add(outcome, of: id, at: timers.now())
      clock.advance(by: every)
    }
  }

  private var isSuspended: Bool { failures.isSuspended(id, at: timers.now()) }

  func testAWeakSignalIsNeverPutAside() {
    fail(.interrupted, count: 15, every: 1)
    for interval in [2, 4, 8, 16] + Array(repeating: 30, count: 20) {
      fail(.interrupted, count: 1, every: TimeInterval(interval))
      XCTAssertFalse(isSuspended)
    }
    fail(.interrupted, count: 20, every: 3)
    XCTAssertFalse(isSuspended)
  }

  func testThirtyInterruptionsInAMinutePutARegistrationAside() {
    fail(.interrupted, count: 29, every: 1)
    XCTAssertFalse(isSuspended)
    fail(.interrupted, count: 1, every: 0)
    XCTAssertTrue(isSuspended)
  }

  func testEachSuspensionDoublesUntilASuccess() {
    for length in [30, 60, 120, 240, 480, 600, 600] {
      fail(.mismatched, count: 2, every: 0)
      XCTAssertFalse(isSuspended)
      fail(.mismatched, count: 1, every: 0)
      XCTAssertEqual(
        failures.nextResumption(after: timers.now()), timers.now() + TimeInterval(length))
      clock.advance(by: TimeInterval(length) - 1)
      XCTAssertTrue(isSuspended)
      clock.advance(by: 1)
      XCTAssertFalse(isSuspended)
      XCTAssertTrue(failures.areRepeated(id))
    }
    XCTAssertTrue(failures.add(.succeeded, of: id, at: timers.now()))
    XCTAssertFalse(failures.areRepeated(id))
    fail(.mismatched, count: 3, every: 0)
    XCTAssertEqual(failures.nextResumption(after: timers.now()), timers.now() + 30)
  }

  func testFailuresAreCountedForEachRegistration() {
    fail(.mismatched, count: 3, every: 0)
    XCTAssertFalse(failures.isSuspended(Data([2]), at: timers.now()))
    failures.forgetAll(except: [Data([2])])
    XCTAssertFalse(isSuspended, "消えた登録の記録が残る")
  }
}
