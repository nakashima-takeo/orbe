import XCTest

@testable import Orbe

@MainActor
final class MenuBarArrivalTests: OrbeTestCase {

  private let t0 = Date(timeIntervalSinceReferenceDate: 0)

  private func at(_ offset: TimeInterval) -> Date { t0.addingTimeInterval(offset) }

  func testExpandReachesOpenAndHolds() {
    let driver = MenuBarArrivalDriver()
    driver.arrived(at: t0)
    XCTAssertEqual(driver.phase.openness, 0, accuracy: 0.001)
    driver.tick(now: at(0.42))
    XCTAssertEqual(driver.phase.openness, 0.5, accuracy: 0.001)
    driver.tick(now: at(0.84))
    XCTAssertEqual(driver.phase.openness, 1, accuracy: 0.001)
    driver.tick(now: at(21.9))
    XCTAssertEqual(driver.phase.openness, 1, accuracy: 0.001)
  }

  func testCollapseTakesSixHundredMillisecondsAndReportsOnce() {
    let driver = MenuBarArrivalDriver()
    driver.arrived(at: t0)
    driver.tick(now: at(1))
    driver.expired(at: at(22))
    XCTAssertEqual(driver.phase.openness, 1, accuracy: 0.001)
    XCTAssertFalse(driver.tick(now: at(22.3)))
    XCTAssertEqual(driver.phase.openness, 0.5, accuracy: 0.001)
    XCTAssertTrue(driver.phase.closing, "収縮の途中は向きを持つ（easing が展開の逆再生にならない）")
    XCTAssertFalse(driver.tick(now: at(22.59)), "撃ち終える前は完了を返さない")
    XCTAssertTrue(driver.tick(now: at(22.6)))
    XCTAssertEqual(driver.phase.openness, 0, accuracy: 0.001)
    XCTAssertEqual(driver.phase, .closed, "閉じ切りは向きを持たない（両向きの見た目が一致する）")
    XCTAssertFalse(driver.tick(now: at(22.7)), "完了は 1 度だけ")
  }

  func testGlossSweepsOncePerArrival() throws {
    let driver = MenuBarArrivalDriver()
    driver.arrived(at: t0)
    driver.tick(now: at(0.5))
    XCTAssertNil(driver.phase.gloss, "1.2s 前は走らない")
    driver.tick(now: at(1.2))
    XCTAssertEqual(try XCTUnwrap(driver.phase.gloss), 0, accuracy: 0.001)
    driver.tick(now: at(1.75))
    XCTAssertEqual(try XCTUnwrap(driver.phase.gloss), 0.5, accuracy: 0.001)
    driver.tick(now: at(2.3))
    XCTAssertEqual(try XCTUnwrap(driver.phase.gloss), 1, accuracy: 0.001, "走り切りの端は 1")
    driver.tick(now: at(2.31))
    XCTAssertNil(driver.phase.gloss)
    for offset in [3.0, 5.0, 12.0, 22.0] {
      driver.tick(now: at(offset))
      XCTAssertNil(driver.phase.gloss, "t0+\(offset): 1 到来につき艶は 1 回だけ")
    }
  }

  func testRestackReplaysGlossWithoutReopening() throws {
    let driver = MenuBarArrivalDriver()
    driver.arrived(at: t0)
    driver.tick(now: at(3))
    driver.arrived(at: at(5))
    XCTAssertEqual(driver.phase.openness, 1, accuracy: 0.001, "再展開しない")
    driver.tick(now: at(5.5))
    XCTAssertNil(driver.phase.gloss)
    driver.tick(now: at(6.2))
    XCTAssertEqual(try XCTUnwrap(driver.phase.gloss), 0, accuracy: 0.001)
    driver.tick(now: at(6.75))
    XCTAssertEqual(try XCTUnwrap(driver.phase.gloss), 0.5, accuracy: 0.001)
    XCTAssertEqual(driver.phase.openness, 1, accuracy: 0.001)
  }

  func testArrivalDuringCollapseResumesFromCurrentOpenness() {
    let driver = MenuBarArrivalDriver()
    driver.arrived(at: t0)
    driver.tick(now: at(1))
    driver.expired(at: at(22))
    driver.tick(now: at(22.3))
    XCTAssertEqual(driver.phase.openness, 0.5, accuracy: 0.001)
    XCTAssertTrue(driver.phase.closing)
    driver.arrived(at: at(22.3))
    XCTAssertEqual(driver.phase.openness, 0.5, accuracy: 0.001, "その場から開き直す")
    XCTAssertFalse(driver.phase.closing, "向きは展開側へ戻る")
    driver.tick(now: at(22.72))
    XCTAssertEqual(driver.phase.openness, 1, accuracy: 0.001)
    XCTAssertFalse(driver.tick(now: at(23)), "収縮は取り消された——②を落とさない")
  }

  func testReduceMotionClearsGlossOnArrival() {
    let driver = MenuBarArrivalDriver()
    driver.arrived(at: t0)
    driver.tick(now: at(1.75))
    XCTAssertNotNil(driver.phase.gloss)
    driver.reduceMotion = true
    driver.arrived(at: at(1.8))
    XCTAssertNil(driver.phase.gloss)
    XCTAssertFalse(driver.isAnimating)
  }

  func testDismissCollapsesQuicklyInsteadOfClosingImmediately() {
    let driver = MenuBarArrivalDriver()
    driver.arrived(at: t0)
    driver.tick(now: at(1))
    driver.dismissed(at: at(1.5))
    XCTAssertEqual(driver.phase.openness, 1, accuracy: 0.001, "撃った瞬間はまだ開いている")
    XCTAssertTrue(driver.isAnimating, "収縮の tween が回る")
    XCTAssertFalse(driver.tick(now: at(1.59)))
    XCTAssertEqual(driver.phase.openness, 0.5, accuracy: 0.001, "180ms の半ばで半分閉じる")
    XCTAssertTrue(driver.phase.closing, "向きは収縮と同じ（同じ動きの尺違い）")
    XCTAssertTrue(driver.tick(now: at(1.7)), "撃ち終えたら②を落とす合図を返す")
    XCTAssertEqual(driver.phase, .closed)
    XCTAssertFalse(driver.isAnimating)
  }

  func testClosedOutDropsTweenImmediately() {
    let driver = MenuBarArrivalDriver()
    driver.arrived(at: t0)
    driver.tick(now: at(1.5))
    driver.closedOut()
    XCTAssertEqual(driver.phase, .closed)
    XCTAssertFalse(driver.isAnimating)
  }

  func testReduceMotionSkipsEveryTween() {
    let driver = MenuBarArrivalDriver()
    driver.reduceMotion = true
    driver.arrived(at: t0)
    XCTAssertEqual(driver.phase, .open)
    XCTAssertFalse(driver.isAnimating)
    for offset in [0.42, 1.75, 5.0, 22.0] {
      driver.tick(now: at(offset))
      XCTAssertEqual(driver.phase, .open, "t0+\(offset)")
      XCTAssertFalse(driver.isAnimating, "t0+\(offset)")
    }
    driver.expired(at: at(22))
    XCTAssertEqual(driver.phase, .closed)
    XCTAssertFalse(driver.isAnimating)
    XCTAssertTrue(driver.tick(now: at(22)), "収縮を待たずその場で②を落とす")
  }

  func testTickerIdlesDuringDwell() {
    let driver = MenuBarArrivalDriver()
    driver.arrived(at: t0)
    XCTAssertTrue(driver.isAnimating)
    driver.tick(now: at(2.3))
    XCTAssertTrue(driver.isAnimating, "艶が走り切るまでは回る")
    driver.tick(now: at(2.31))
    XCTAssertFalse(driver.isAnimating)
    for offset in [5.0, 15.0] {
      driver.tick(now: at(offset))
      XCTAssertFalse(driver.isAnimating, "t0+\(offset): 滞留中は止まる")
    }
    driver.expired(at: at(22))
    XCTAssertTrue(driver.isAnimating)
    driver.tick(now: at(22.6))
    XCTAssertFalse(driver.isAnimating)
  }
}
