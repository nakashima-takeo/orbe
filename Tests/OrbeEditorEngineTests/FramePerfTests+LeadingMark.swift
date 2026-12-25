import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest
import os

@testable import OrbeEditorEngine

extension FramePerfTests {
  func testDraggingTheLeadingMarkOfAWrappedDiff() throws {
    try measureLeadingMarkDrag()
  }

  func measureLeadingMarkDrag() throws {
    let old = try open(
      Self.swiftSource(bytes: 1_000_000).replacingOccurrences(of: "Item", with: "Old"))
    let source = DocumentRowSource(old.document)
    let opened = try attach(
      Self.swiftSource(bytes: 1_000_000), pointer: Self.pointerSpot)
    let surface = opened.surface
    surface.setPresentation(
      Self.pullRequestPresentation(columns: 2), rows: SurfaceRows())
    let recorder = SurfaceZonesTests.MarkRecorder()
    var rows = Self.pullRequestInlineRows(
      lineCount: opened.document.text.lineCount, source: source, oneHunk: true)
    rows.leadingMarkTarget = recorder
    surface.setRows(rows)
    surface.isEditable = false
    surface.scroll(to: RowPosition(line: opened.document.text.lineCount / 2))
    waitUntilIdle(surface)
    let window = try XCTUnwrap(surface.placed.view.window as? PointerWindow)
    let top = surface.config.topInset + surface.config.lineHeight / 2
    let bottom = surface.size.height + 40
    var points: [CGPoint] = []
    var y = top
    while y < bottom {
      points.append(CGPoint(x: 12, y: y))
      y += 3
    }
    let outside = points.count
    points += Array(repeating: CGPoint(x: 12, y: bottom), count: Int(1 / 0.0057))
    reset(surface)
    let before = surface.scrollPosition.y
    let cpu = dragLeadingMark(surface, window, through: points, autoscrollFrom: outside)
    waitUntilIdle(surface)
    XCTAssertEqual(recorder.lines.count, 1, "前提: 印を押して引き、離した")
    XCTAssertGreaterThan(surface.scrollPosition.y, before, "前提: 引いている間に自動スクロールした")
    let scrolled = totals(surface)
    let label = "1MB wrapped pr mark drag"
    report(label, "drag", scrolled)
    print(
      "PERF-FRAMES", label, "main CPU p50", Self.ms(Self.quantile(cpu, 0.5)), "p99",
      Self.ms(Self.quantile(cpu, 0.99)), "/ events", cpu.count)
    XCTAssertLessThanOrEqual(Self.quantile(cpu, 0.99), 1, "引く 1 回の main の仕事")
  }

  func dragLeadingMark(
    _ surface: MetalTextSurface, _ window: PointerWindow, through points: [CGPoint],
    autoscrollFrom: Int
  ) -> [Double] {
    let done = DispatchSemaphore(value: 0)
    let target = Transfer(value: surface)
    let windowTarget = Transfer(value: window)
    let durations = OSAllocatedUnfairLock(initialState: [Double]())
    let thread = Thread {
      let start = CACurrentMediaTime()
      for k in 0...points.count {
        let point = points[min(k, points.count - 1)]
        while CACurrentMediaTime() < start + Double(k) * 0.0057 { usleep(200) }
        DispatchQueue.main.async {
          MainActor.assumeIsolated {
            let surface = target.value
            let window = windowTarget.value
            let windowPoint = surface.placed.view.convert(point, to: nil)
            window.pointer = windowPoint
            let type: NSEvent.EventType =
              k == 0 ? .leftMouseDown : k == points.count ? .leftMouseUp : .leftMouseDragged
            guard
              let event = NSEvent.mouseEvent(
                with: type, location: windowPoint, modifierFlags: [],
                timestamp: CACurrentMediaTime(), windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1)
            else { return }
            let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            switch type {
            case .leftMouseDown: surface.placed.view.mouseDown(with: event)
            case .leftMouseUp: surface.placed.view.mouseUp(with: event)
            default:
              if k < autoscrollFrom || !surface.placed.view.pointer.isAutoscrolling {
                surface.placed.view.mouseDragged(with: event)
              } else {
                surface.placed.view.pointer.frame(now: CACurrentMediaTime())
              }
            }
            let cpu = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) / 1e9
            if type == .leftMouseDragged { durations.withLock { $0.append(cpu) } }
          }
        }
      }
      done.signal()
    }
    thread.qualityOfService = .userInteractive
    thread.start()
    while done.wait(timeout: .now()) == .timedOut {
      RunLoop.main.run(until: Date().addingTimeInterval(0.002))
    }
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    return durations.withLock { $0 }.sorted()
  }
}
