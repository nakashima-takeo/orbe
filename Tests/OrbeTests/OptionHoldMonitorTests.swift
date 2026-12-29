import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

final class OptionHoldMonitorTests: OrbeTestCase {
  private final class Subject {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.borderless],
      backing: .buffered, defer: false)
    let monitor: OptionHoldMonitor
    let option: OptionHoldDriver
    var changes: [Bool] = []

    init() {
      window.isReleasedWhenClosed = false
      monitor = OptionHoldMonitor(window: window)
      option = OptionHoldDriver(monitor, in: window)
      monitor.windowAllows = { true }
      monitor.onChange = { [unowned self] in changes.append(monitor.isHolding) }
    }
  }

  func testAMissedReleaseEndsTheHoldOnTheNextCheck() {
    let subject = Subject()
    subject.option.hold()
    XCTAssertEqual(subject.changes, [true], "前提")

    subject.option.actualModifiers = []
    pumpMain(
      until: { !subject.monitor.isHolding }, timeout: OptionHoldDetector.checkInterval * 5,
      "成立中の確かめが終わらせる")

    XCTAssertEqual(subject.changes, [true, false])
  }

  func testAClickWhileWaitingSkipsThePress() throws {
    let subject = Subject()
    subject.option.send(.option)
    let click = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .leftMouseDown, location: NSPoint(x: 10, y: 10), modifierFlags: .option,
        timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: subject.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
        pressure: 1))

    NSApp.sendEvent(click)
    XCTAssertTrue(
      holds(for: OptionHoldDetector.delay * 2) { subject.changes.isEmpty }, "間合いが過ぎても成立しない")
  }

  func testAKeyEndsTheHoldBeforeItIsDelivered() throws {
    let subject = Subject()
    subject.option.hold()
    XCTAssertEqual(subject.changes, [true], "前提")
    let key = try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .option,
        timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: subject.window.windowNumber, context: nil, characters: "π",
        charactersIgnoringModifiers: "p", isARepeat: false, keyCode: 35))

    NSApp.sendEvent(key)

    XCTAssertEqual(subject.changes, [true, false])
  }
}
