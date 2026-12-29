import XCTest

@testable import Orbe

final class CmdDoubleTapTests: OrbeTestCase {
  private var detector = CmdDoubleTapDetector()

  @discardableResult
  private func tap(down: TimeInterval, up: TimeInterval) -> Bool {
    _ = detector.flagsChanged(.commandOnly, at: down)
    return detector.flagsChanged(.none, at: up)
  }

  func testReleaseIntervalBoundaryFires() {
    XCTAssertFalse(tap(down: 0.00, up: 0.10))
    XCTAssertTrue(tap(down: 0.20, up: 0.45), "0.45 - 0.10 = 0.35 は境界内")
  }

  func testLongPressTapsStillFire() {
    XCTAssertFalse(tap(down: 0.0, up: 2.0))
    XCTAssertTrue(tap(down: 2.1, up: 2.3))
  }

  func testStateResetsAfterFire() {
    tap(down: 0.0, up: 0.1)
    XCTAssertTrue(tap(down: 0.2, up: 0.3))
    XCTAssertFalse(tap(down: 0.4, up: 0.5), "発火直後の 1 タップでは発火しない")
    XCTAssertTrue(tap(down: 0.6, up: 0.7), "その次のタップで再び発火する")
  }

  func testLateSecondReleaseStartsNewSequence() {
    XCTAssertFalse(tap(down: 0.0, up: 0.1))
    XCTAssertFalse(tap(down: 0.2, up: 1.0), "0.9s 間隔は不成立")
    XCTAssertTrue(tap(down: 1.1, up: 1.2), "遅れた解放を 1 回目として次のタップで成立")
  }

  func testInterruptDuringPressInvalidates() {
    _ = detector.flagsChanged(.commandOnly, at: 0.0)
    detector.interrupt()
    XCTAssertFalse(detector.flagsChanged(.none, at: 0.1))
    XCTAssertFalse(tap(down: 0.2, up: 0.3), "汚れたタップは 1 回目に数えない")
    XCTAssertTrue(tap(down: 0.4, up: 0.5), "クリーンな 2 タップ目で成立する")
  }

  func testInterruptBetweenTapsInvalidates() {
    tap(down: 0.0, up: 0.05)
    detector.interrupt()
    XCTAssertFalse(tap(down: 0.1, up: 0.2))
  }

  func testOtherModifierPoisonsUntilAllReleased() {
    _ = detector.flagsChanged(.commandOnly, at: 0.0)
    _ = detector.flagsChanged(.other, at: 0.02)
    XCTAssertFalse(detector.flagsChanged(.commandOnly, at: 0.04), "⇧ を離しても開始しない")
    XCTAssertFalse(detector.flagsChanged(.none, at: 0.06))
    XCTAssertFalse(tap(down: 0.1, up: 0.15), "全解放後の 1 タップ目では発火しない")
    XCTAssertTrue(tap(down: 0.2, up: 0.25))
  }
}
