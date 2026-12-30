import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest
import os

@testable import Orbe
@testable import OrbeEditorEngine

@MainActor
final class EditorPresentPerfTests: OrbeTestCase {
  private static let signposter = OSSignposter(
    subsystem: "dev.orbe.perf", category: "editor-present")

  override static var presentsOnScreen: Bool { true }

  override func setUpWithError() throws {
    try super.setUpWithError()
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment["ORBE_EDITOR_PRESENT"] == "1",
      "ORBE_EDITOR_PRESENT=1 で走る")
    NSApplication.shared.setActivationPolicy(.accessory)
  }

  func testScrolling() throws {
    let (window, document) = try show()
    defer { window.orderOut(nil) }
    drag(document.surface.placeView, seconds: 3, speed: 2400)
    runShownWindow(for: 1)
    for _ in 0..<3 {
      flick(document.surface.placeView, peak: 6000)
      runShownWindow(for: 2.5)
    }
  }

  private func show() throws -> (NSWindow, EditorDocument) {
    let host = try editorWindow()
    host.window.orderFrontRegardless()
    let document = try host.tab.faces.editor.open(
      try caseFile("big.swift", EditorTypingPerfTests.swiftSource(bytes: 1_000_000)), as: .pinned)
    host.pane.layoutSubtreeIfNeeded()
    XCTAssertTrue(document.waitUntilCaughtUp(timeout: 60))
    runShownWindow(for: 1)
    let surface = try XCTUnwrap(document.surface as? MetalTextSurface)
    XCTAssertTrue(surface.stack?.visible == true, "前提: 窓が見えていると面の並びが知っている")
    return (host.window, document)
  }

  private func drag(_ view: NSView, seconds: Double, speed: Double) {
    let step = 0.0057
    var events = [Planned(at: 0, phase: 1, dy: 0)]
    for k in 1...Int(seconds / step) {
      events.append(Planned(at: Double(k) * step, phase: 2, dy: -speed * step))
    }
    events.append(Planned(at: seconds + step, phase: 4, dy: 0))
    feed(view, events)
  }

  private func flick(_ view: NSView, peak: Double) {
    let step = 0.0057
    var events = [Planned(at: 0, phase: 1, dy: 0)]
    let ramp = Int(0.08 / step)
    for k in 1...ramp {
      events.append(
        Planned(at: Double(k) * step, phase: 2, dy: -peak * Double(k) / Double(ramp) * step))
    }
    var t = Double(ramp + 1) * step
    events.append(Planned(at: t, phase: 4, dy: 0))
    var d = -peak * step
    events.append(Planned(at: t, momentum: 1, dy: d))
    while abs(d) > 0.5 {
      t += step
      d *= 0.95
      events.append(Planned(at: t, momentum: 2, dy: d))
    }
    events.append(Planned(at: t + step, momentum: 3, dy: 0))
    feed(view, events)
  }

  private struct Planned {
    var at: Double
    var phase: Int64 = 0
    var momentum: Int64 = 0
    var dy: Double
  }

  private func feed(_ view: NSView, _ events: [Planned]) {
    let scrolling = Self.signposter.beginInterval("scrolling")
    defer { Self.signposter.endInterval("scrolling", scrolling) }
    let done = DispatchSemaphore(value: 0)
    let target = UncheckedView(view: view)
    let thread = Thread {
      let start = CACurrentMediaTime()
      for planned in events {
        while CACurrentMediaTime() < start + planned.at { usleep(200) }
        guard
          let event = CGEvent(
            scrollWheelEvent2Source: SyntheticInput.source, units: .pixel, wheelCount: 1,
            wheel1: Int32(planned.dy), wheel2: 0, wheel3: 0)
        else { continue }
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: planned.phase)
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: planned.momentum)
        event.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: planned.dy)
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: planned.dy)
        event.timestamp = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let wrapped = UncheckedEvent(event: event)
        DispatchQueue.main.async {
          MainActor.assumeIsolated {
            if let event = NSEvent(cgEvent: wrapped.event) { target.view.scrollWheel(with: event) }
          }
        }
      }
      done.signal()
    }
    thread.qualityOfService = .userInteractive
    thread.start()
    while done.wait(timeout: .now()) == .timedOut { runShownWindow(for: 0.002) }
  }
}

private struct UncheckedView: @unchecked Sendable {
  let view: NSView
}

private struct UncheckedEvent: @unchecked Sendable {
  let event: CGEvent
}
