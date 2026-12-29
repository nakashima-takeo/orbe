import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

final class WindowMouseDeliveryTests: OrbeTestCase {
  private func shown(_ content: NSView) -> NSWindow {
    let window = NSWindow(
      contentRect: content.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = content
    holdUntilTestEnds(window)
    placeOffscreen(window)
    flush(window)
    return window
  }

  private func shownFake(_ content: NSView) -> OrbeWindowFake {
    let window = OrbeWindowFake(
      contentRect: content.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = content
    holdUntilTestEnds(window)
    placeOffscreen(window)
    return window
  }

  private func assertNoReleaseLeft(file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertNil(
      NSApp.nextEvent(matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true),
      "離すイベントがキューに残らない", file: file, line: line)
  }

  private static func nextReleaseOrSentinel(
    inMode mode: RunLoop.Mode, dequeue: Bool
  ) -> NSEvent? {
    let sentinel = NSEvent.otherEvent(
      with: .applicationDefined, location: .zero, modifierFlags: [],
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
      subtype: 0, data1: 0, data2: 0)!
    NSApp.postEvent(sentinel, atStart: true)
    var result: NSEvent?
    defer {
      if !(dequeue && result?.type == .applicationDefined) {
        _ = NSApp.nextEvent(
          matching: .applicationDefined, until: .distantPast, inMode: mode, dequeue: true)
      }
    }
    result = NSApp.nextEvent(
      matching: [.leftMouseUp, .applicationDefined],
      until: Date().addingTimeInterval(1), inMode: mode, dequeue: dequeue)
    return result
  }

  func testClickingATextFieldReturnsAndEditsIt() {
    let content = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 80))
    let pressed = NSTextField(string: "押す入力欄")
    pressed.frame = NSRect(x: 20, y: 44, width: 200, height: 24)
    let other = NSTextField(string: "別の入力欄")
    other.frame = NSRect(x: 20, y: 12, width: 200, height: 24)
    content.addSubview(pressed)
    content.addSubview(other)
    let window = shown(content)
    window.makeFirstResponder(other)
    XCTAssertTrue((window.firstResponder as? NSTextView)?.delegate === other, "前提: 別の入力欄が編集を受けている")

    deliverClick(at: NSPoint(x: pressed.frame.midX, y: pressed.frame.midY), in: window)

    XCTAssertTrue((window.firstResponder as? NSTextView)?.delegate === pressed, "押した入力欄が編集を受ける")
    assertNoReleaseLeft()
  }

  func testClickingAPlainViewDeliversTheReleaseAtThePressedPoint() {
    final class Recorder: NSView {
      var downs: [(NSPoint, Int)] = []
      var ups: [(NSPoint, Int)] = []
      override func mouseDown(with event: NSEvent) {
        downs.append((event.locationInWindow, event.eventNumber))
      }
      override func mouseUp(with event: NSEvent) {
        ups.append((event.locationInWindow, event.eventNumber))
      }
    }
    let recorder = Recorder(frame: NSRect(x: 0, y: 0, width: 240, height: 80))
    let window = shownFake(recorder)
    let point = NSPoint(x: 150, y: 30)

    deliverClick(at: point, in: window)

    XCTAssertEqual(recorder.downs.map(\.0), [point], "押下が押した点で 1 回届く")
    XCTAssertEqual(recorder.ups.map(\.0), [point], "離すイベントが押した点で 1 回届く")
    XCTAssertEqual(recorder.downs.map(\.1), recorder.ups.map(\.1), "押下と離上で eventNumber が一致する")
    assertNoReleaseLeft()
  }

  func testClickingSelectableTextReturnsAndFocusesIt() {
    let host = NSHostingView(
      rootView: Text("選べる文字").textSelection(.enabled).frame(width: 300, height: 40))
    host.frame = NSRect(x: 0, y: 0, width: 300, height: 40)
    let window = shown(host)
    let inHost = { (window.firstResponder as? NSView)?.isDescendant(of: host) == true }
    XCTAssertFalse(inHost(), "前提: 焦点は文字に無い")

    deliverClick(at: NSPoint(x: host.bounds.midX, y: host.bounds.midY), in: window)

    XCTAssertTrue(inHost(), "押した文字が焦点を取る")
    assertNoReleaseLeft()
  }

  func testTrackingLoopReceivesReleaseAtPressedPointOnceWithoutDuplicateMouseUp() {
    final class TrackingView: NSView {
      var downNumber: Int?
      var tracked: NSEvent?
      var secondPoll: NSEvent?
      var mouseUpCount = 0

      override func mouseDown(with event: NSEvent) {
        downNumber = event.eventNumber
        tracked = NSApp.nextEvent(
          matching: [.leftMouseUp, .leftMouseDragged], until: .distantFuture,
          inMode: .eventTracking, dequeue: true)
        secondPoll = WindowMouseDeliveryTests.nextReleaseOrSentinel(
          inMode: .eventTracking, dequeue: true)
      }

      override func mouseUp(with event: NSEvent) {
        mouseUpCount += 1
      }
    }

    let view = TrackingView(frame: NSRect(x: 0, y: 0, width: 240, height: 80))
    let window = shownFake(view)
    let point = NSPoint(x: 132, y: 44)

    deliverClick(at: point, in: window)

    XCTAssertEqual(view.tracked?.type, .leftMouseUp, "追跡ループが離すイベントを受け取る")
    XCTAssertEqual(view.tracked?.locationInWindow, point, "追跡ループの離すイベントが押した点の窓座標を保つ")
    XCTAssertEqual(view.tracked?.eventNumber, view.downNumber, "押下と離上で eventNumber が一致する")
    XCTAssertEqual(
      view.secondPoll?.type, .applicationDefined, "消費済みの離すイベントは再供給されず元実装の番兵が返る")
    XCTAssertEqual(view.mouseUpCount, 0, "追跡ループが消費した離すイベントは mouseUp へ重複配送されない")
    assertNoReleaseLeft()
  }

  func testWindowTrackEventsReceivesReleaseAtPressedPointWithoutDuplicateMouseUp() {
    final class TrackEventsView: NSView {
      var trackedPoint: NSPoint?
      var mouseUpCount = 0

      override func mouseDown(with event: NSEvent) {
        window?.trackEvents(
          matching: [.leftMouseUp, .leftMouseDragged], timeout: NSEvent.foreverDuration,
          mode: .eventTracking
        ) { next, stop in
          if next?.type == .leftMouseUp {
            self.trackedPoint = next?.locationInWindow
            stop.pointee = true
          }
        }
      }

      override func mouseUp(with event: NSEvent) {
        mouseUpCount += 1
      }
    }

    let view = TrackEventsView(frame: NSRect(x: 0, y: 0, width: 240, height: 80))
    let window = shownFake(view)
    let point = NSPoint(x: 88, y: 26)

    deliverClick(at: point, in: window)

    XCTAssertEqual(view.trackedPoint, point, "trackEvents が押した点の離すイベントを受け取る")
    XCTAssertEqual(view.mouseUpCount, 0, "trackEvents で消費済みなら mouseUp を重複配送しない")
    assertNoReleaseLeft()
  }

  func testNonBlockingNextEventQueriesDoNotConsumePendingRelease() {
    final class PollingView: NSView {
      var pastDequeue: NSEvent?
      var nilDateDequeue: NSEvent?
      var peekOnly: NSEvent?
      var ups: [NSPoint] = []

      override func mouseDown(with event: NSEvent) {
        pastDequeue = NSApp.nextEvent(
          matching: .leftMouseUp, until: .distantPast, inMode: .default, dequeue: true)
        nilDateDequeue = NSApp.nextEvent(
          matching: .leftMouseUp, until: nil, inMode: .default, dequeue: true)
        peekOnly = WindowMouseDeliveryTests.nextReleaseOrSentinel(
          inMode: .default, dequeue: false)
      }

      override func mouseUp(with event: NSEvent) {
        ups.append(event.locationInWindow)
      }
    }

    let view = PollingView(frame: NSRect(x: 0, y: 0, width: 240, height: 80))
    let window = shownFake(view)
    let point = NSPoint(x: 64, y: 52)

    deliverClick(at: point, in: window)

    XCTAssertNil(view.pastDequeue, "distantPast の照会では消費しない")
    XCTAssertNil(view.nilDateDequeue, "期限 nil の照会では消費しない")
    XCTAssertEqual(
      view.peekOnly?.type, .applicationDefined,
      "dequeue: false のブロッキング照会では離すイベントを返さず元実装の番兵が返る")
    XCTAssertEqual(view.ups, [point], "未消費の離すイベントが押した点で 1 回届く")
    assertNoReleaseLeft()
  }

  func testNextEventImplementationRestoresAndEventNumbersIncrease() throws {
    final class NumberRecorder: NSView {
      var numbers: [Int] = []
      override func mouseDown(with event: NSEvent) { numbers.append(event.eventNumber) }
    }

    let selector = #selector(NSApplication.nextEvent(matching:until:inMode:dequeue:))
    let method = try XCTUnwrap(class_getInstanceMethod(NSApplication.self, selector))
    let before = method_getImplementation(method)
    let view = NumberRecorder(frame: NSRect(x: 0, y: 0, width: 120, height: 60))
    let window = shownFake(view)

    deliverClick(at: NSPoint(x: 40, y: 30), in: window)
    let afterFirst = method_getImplementation(method)
    deliverClick(at: NSPoint(x: 40, y: 30), in: window)
    let afterSecond = method_getImplementation(method)

    XCTAssertEqual(afterFirst, before, "1 回目の配送後に元の IMP へ戻る")
    XCTAssertEqual(afterSecond, before, "2 回目の配送後に元の IMP へ戻る")
    XCTAssertEqual(view.numbers.count, 2)
    XCTAssertLessThan(view.numbers[0], view.numbers[1], "連続クリックで eventNumber が単調増加する")
  }

  func testPlainClickRunsLayoutPassBetweenDownAndUp() {
    final class LayoutOrderView: NSView {
      var trace: [String] = []

      override func mouseDown(with event: NSEvent) {
        trace.append("down")
        needsLayout = true
      }

      override func layout() {
        super.layout()
        if trace.last == "down" {
          trace.append("layout")
        }
      }

      override func mouseUp(with event: NSEvent) {
        trace.append("up")
      }
    }

    let view = LayoutOrderView(frame: NSRect(x: 0, y: 0, width: 120, height: 60))
    let window = shownFake(view)
    flush(window)
    view.trace.removeAll()

    deliverClick(at: NSPoint(x: 40, y: 30), in: window)

    XCTAssertEqual(view.trace, ["down", "layout", "up"], "押下の更新パスが離上より前に走る")
    assertNoReleaseLeft()
  }

  func testARightClickArrivesAtThePressedPointAsTheRightButton() {
    final class Recorder: NSView {
      var presses: [NSPoint] = []
      var releases: [NSPoint] = []
      var buttons: [Int] = []
      override func rightMouseDown(with event: NSEvent) {
        presses.append(event.locationInWindow)
        buttons.append(event.buttonNumber)
      }
      override func rightMouseUp(with event: NSEvent) {
        releases.append(event.locationInWindow)
        buttons.append(event.buttonNumber)
      }
    }
    let recorder = Recorder(frame: NSRect(x: 0, y: 0, width: 240, height: 80))
    let window = shownFake(recorder)
    let point = NSPoint(x: 150, y: 30)

    deliverRightClick(at: point, in: window)

    XCTAssertEqual(recorder.presses, [point])
    XCTAssertEqual(recorder.releases, [point])
    XCTAssertEqual(recorder.buttons, [1, 1])
  }

  func testARightClickIsNotATapInSwiftUI() {
    final class Counter { var taps = 0 }
    let counter = Counter()
    let host = NSHostingView(
      rootView: Color.clear.contentShape(Rectangle()).onTapGesture { counter.taps += 1 })
    host.frame = NSRect(x: 0, y: 0, width: 240, height: 80)
    let window = shown(host)
    let point = NSPoint(x: 150, y: 30)

    deliverRightClick(at: point, in: window)
    deliverClick(at: point, in: window)
    pumpMain(until: { counter.taps > 0 }, "左クリックはタップになる")
    XCTAssertEqual(counter.taps, 1)
  }
}
