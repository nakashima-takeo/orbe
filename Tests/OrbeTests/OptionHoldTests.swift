import AppKit
import XCTest

@testable import Orbe

final class OptionHoldTests: OrbeTestCase {
  private var detector = OptionHoldDetector()
  private let delay = OptionHoldDetector.delay

  private func press(at time: TimeInterval = 0, pointer: CGPoint = .zero, buttonDown: Bool = false)
  {
    detector.modifiersChanged(
      .optionOnly, mouseButtonDown: buttonDown, pointer: pointer, at: time)
  }

  private func expire(
    at time: TimeInterval? = nil, modifiers: OptionHoldDetector.Modifiers = .optionOnly,
    buttonDown: Bool = false, pointer: CGPoint = .zero, windowAllows: Bool = true
  ) {
    detector.expire(
      at: time ?? delay, modifiers: modifiers, mouseButtonDown: buttonDown, pointer: pointer,
      windowAllows: windowAllows)
  }

  func testHoldingOptionAloneBeginsAfterTheDelayAndEndsOnRelease() {
    press()
    XCTAssertEqual(detector.waitingSince, 0)
    XCTAssertFalse(detector.isHolding, "押した瞬間には成立しない")

    expire()
    XCTAssertTrue(detector.isHolding)

    detector.modifiersChanged(.none, mouseButtonDown: false, pointer: .zero, at: 1)
    XCTAssertFalse(detector.isHolding)
  }

  func testMouseDuringTheHoldKeepsIt() {
    press()
    expire()
    detector.mouseDown()
    XCTAssertTrue(detector.isHolding)
  }

  func testPointerJitterWithinToleranceStillBegins() {
    press(pointer: CGPoint(x: 10, y: 10))
    expire(pointer: CGPoint(x: 12, y: 13))
    XCTAssertTrue(detector.isHolding)
  }

  func testInputWhileWaitingSkipsThePress() {
    press()
    detector.keyDown()
    expire()
    XCTAssertFalse(detector.isHolding, "⌥＋字")

    detector.modifiersChanged(.none, mouseButtonDown: false, pointer: .zero, at: 1)
    press(at: 2)
    detector.mouseDown()
    expire(at: 2 + delay)
    XCTAssertFalse(detector.isHolding, "⌥クリック")
  }

  func testPointerMovedBeyondToleranceSkips() {
    press(pointer: .zero)
    expire(pointer: CGPoint(x: OptionHoldDetector.pointerTolerance + 1, y: 0))
    XCTAssertFalse(detector.isHolding)
  }

  func testDeadlineChecksTheActualStateAndTheWindow() {
    for (modifiers, buttonDown, allows) in [
      (OptionHoldDetector.Modifiers.none, false, true), (.other, false, true),
      (.optionOnly, true, true), (.optionOnly, false, false),
    ] {
      detector = OptionHoldDetector()
      press()
      expire(modifiers: modifiers, buttonDown: buttonDown, windowAllows: allows)
      XCTAssertFalse(detector.isHolding, "\(modifiers) / ボタン \(buttonDown) / 窓 \(allows)")
    }
  }

  func testOptionPressedDuringADragSkips() {
    press(buttonDown: true)
    XCTAssertNil(detector.waitingSince)
    expire()
    XCTAssertFalse(detector.isHolding)
  }

  func testSkippedPressWaitsUntilEveryModifierIsReleased() {
    detector.modifiersChanged(.other, mouseButtonDown: false, pointer: .zero, at: 0)
    press(at: 0.1)
    XCTAssertNil(detector.waitingSince, "⌘ を離して ⌥ だけ残っても待ちに入らない")

    detector.modifiersChanged(.none, mouseButtonDown: false, pointer: .zero, at: 0.2)
    press(at: 0.3)
    XCTAssertEqual(detector.waitingSince, 0.3, "全部離した後の押下は待ちに入る")
  }

  func testKeyOrAnotherModifierEndsTheHoldAndSkips() {
    press()
    expire()
    detector.keyDown()
    XCTAssertFalse(detector.isHolding, "キーで終わる")
    press(at: 1)
    XCTAssertNil(detector.waitingSince)

    detector = OptionHoldDetector()
    press()
    expire()
    detector.modifiersChanged(.other, mouseButtonDown: false, pointer: .zero, at: 1)
    XCTAssertFalse(detector.isHolding, "⌥⌘ で終わる")
  }

  func testCheckEndsTheHoldWhenTheActualStateChanged() {
    press()
    expire()
    detector.check(.optionOnly)
    XCTAssertTrue(detector.isHolding)
    detector.check(.none)
    XCTAssertFalse(detector.isHolding)
    press(at: 1)
    XCTAssertEqual(detector.waitingSince, 1, "離していたので次の押下から始められる")

    detector = OptionHoldDetector()
    press()
    expire()
    detector.check(.other)
    XCTAssertFalse(detector.isHolding)
    press(at: 1)
    XCTAssertNil(detector.waitingSince, "ほかの修飾が残っていたので全部離すまで始めない")
  }

  func testCancelReturnsToIdle() {
    press()
    expire()
    detector.cancel()
    XCTAssertFalse(detector.isHolding)
    press(at: 1)
    XCTAssertEqual(detector.waitingSince, 1)
  }

  func testClassifyIgnoresSideCapsLockAndFunction() {
    XCTAssertEqual(OptionHoldDetector.classify([]), .none)
    XCTAssertEqual(OptionHoldDetector.classify(.option), .optionOnly)
    XCTAssertEqual(OptionHoldDetector.classify([.option, .capsLock, .function]), .optionOnly)
    XCTAssertEqual(
      OptionHoldDetector.classify(
        NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.option.rawValue | 0x40)),
      .optionOnly, "右の ⌥")
    XCTAssertEqual(OptionHoldDetector.classify([.option, .command]), .other)
    XCTAssertEqual(OptionHoldDetector.classify(.shift), .other)
  }
}
