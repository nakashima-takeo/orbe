import AppKit
import OrbeEditorCore
import XCTest
import os

@testable import OrbeEditorEngine

extension FramePerfTests {
  func testTyping() throws {
    try measureStrokes("typing", Self.type)
    let long = try attach(String(repeating: "a", count: 9_990) + "\nnext\n")
    long.surface.updateFocus(true)
    long.surface.selectedRange = NSRange(location: 9_990, length: 0)
    reset(long.surface)
    let main = typeKeys(long.surface, count: 60, interval: 0.05, stroke: Self.type)
    print(
      "PERF-FRAMES typing long-line main CPU p50", Self.ms(Self.quantile(main.cpu, 0.5)), "p99",
      Self.ms(Self.quantile(main.cpu, 0.99)), "/ main wall (参考) p99",
      Self.ms(Self.quantile(main.wall, 0.99)))
    XCTAssertLessThanOrEqual(Self.quantile(main.cpu, 0.99), 1, "長い行の行末の打鍵 1 回の main の仕事")
  }

  func testComposition() throws {
    let warm = try attach("warm\n")
    for k in 0..<20 { Self.compose(warm.surface, k) }
    try measureStrokes("composition", Self.compose)
  }

  func testManyCursorsDoNotStallTheBlink() throws {
    let opened = try attach(Self.swiftSource(bytes: 1_000_000))
    let surface = opened.surface
    let text = opened.document.text
    let cursors = (0..<CursorList.limit).map { Cursor(text.lineStart($0 * 4)) }
    surface.inputScope {
      surface.editor.select(
        CursorList(cursors[0], others: Array(cursors.dropFirst())), reveal: .none)
    }
    surface.updateFocus(true)
    waitUntilIdle(surface)
    reset(surface)
    RunLoop.main.run(until: Date().addingTimeInterval(2))
    let cpu = totals(surface).cpu.sorted()
    XCTAssertGreaterThanOrEqual(cpu.count, 3, "前提: 点滅の刻みで描いた")
    print(
      "PERF-FRAMES 10000-cursors idle frame CPU p50", Self.ms(Self.quantile(cpu, 0.5)), "max",
      Self.ms((cpu.last ?? 0) * 1000))
    XCTAssertLessThan(cpu.last ?? 0, HeadlessDriver.period, "1 刻みに収まる")
  }

  private func measureStrokes(
    _ scenario: String, _ stroke: @escaping @MainActor (MetalTextSurface, Int) -> Void
  ) throws {
    var medians: [String: Double] = [:]
    for (label, bytes) in [("200KB", 200_000), ("1MB", 1_000_000)] {
      let opened = try attach(Self.swiftSource(bytes: bytes))
      for (name, median) in gateStrokes(opened, scenario: scenario, label: label, stroke: stroke) {
        medians[name] = median
      }
      if scenario == "typing", label == "1MB" { try measureBlinkWakes(opened.surface) }
    }
    for interval in ["100ms", "33ms"] {
      let difference = abs((medians["1MB \(interval)"] ?? 0) - (medians["200KB \(interval)"] ?? 0))
      XCTAssertLessThan(difference, 2, "\(interval): 1MB と 200KB で差が無い")
    }
  }

  func gateStrokes(
    _ opened: Opened, scenario: String, label: String, caret: Int? = nil,
    stroke: @escaping @MainActor (MetalTextSurface, Int) -> Void
  ) -> [String: Double] {
    var medians: [String: Double] = [:]
    opened.surface.updateFocus(true)
    let middle = opened.document.text.lineCount / 2
    opened.surface.selectedRange = NSRange(
      location: caret ?? opened.document.text.lineStart(middle) + 4, length: 0)
    opened.surface.reveal(
      NSRange(location: opened.surface.caretLocation, length: 0), policy: .center)
    waitUntilIdle(opened.surface)
    for interval in [0.1, 1.0 / 30] {
      let name = "\(label) \(Int((interval * 1000).rounded()))ms"
      reset(opened.surface)
      let main = typeKeys(opened.surface, count: 60, interval: interval, stroke: stroke)
      waitUntilIdle(opened.surface)
      let typing = totals(opened.surface).typing.sorted()
      XCTAssertGreaterThanOrEqual(typing.count, 55, "\(name): 前提: 打鍵が画面に出た")
      let median = Self.quantile(typing, 0.5)
      medians[name] = median
      print(
        "PERF-FRAMES \(scenario)", name, "keystroke→present median", Self.ms(median), "p95",
        Self.ms(Self.quantile(typing, 0.95)), "max", Self.ms((typing.last ?? 0) * 1000),
        "/ main CPU p50", Self.ms(Self.quantile(main.cpu, 0.5)), "p99",
        Self.ms(Self.quantile(main.cpu, 0.99)), "/ main wall (参考) p99",
        Self.ms(Self.quantile(main.wall, 0.99)))
      XCTAssertLessThanOrEqual(median, 12.5, "\(name): 打鍵→present の中央値")
      XCTAssertLessThanOrEqual(Self.quantile(typing, 0.95), 17, "\(name): 打鍵→present の p95")
      XCTAssertLessThanOrEqual(Self.quantile(main.cpu, 0.99), 1, "\(name): 打鍵 1 回の main の仕事")
    }
    return medians
  }

  static func type(_ surface: MetalTextSurface, _ k: Int) {
    surface.editor.perform(.insert(k % 7 == 6 ? " " : "x"))
  }

  private static func compose(_ surface: MetalTextSurface, _ k: Int) {
    let length = k % 20 + 1
    let reading = String(repeating: "か", count: length)
    let whole = NSRange(location: NSNotFound, length: 0)
    if length == 20 {
      surface.placed.view.insertText(reading, replacementRange: whole)
    } else {
      surface.placed.view.setMarkedText(
        reading, selectedRange: NSRange(location: length, length: 0), replacementRange: whole)
    }
  }

  private func measureBlinkWakes(_ surface: MetalTextSurface) throws {
    waitUntilIdle(surface)
    let before = wakes(surface)
    RunLoop.main.run(until: Date().addingTimeInterval(2))
    let focused = wakes(surface) - before
    surface.updateFocus(false)
    waitUntilIdle(surface)
    let idle = wakes(surface)
    RunLoop.main.run(until: Date().addingTimeInterval(1))
    let unfocused = wakes(surface) - idle
    print("PERF-FRAMES blink wakes/2s focused", focused, "unfocused/s", unfocused)
    XCTAssertTrue((3...5).contains(focused), "焦点のある面は点滅の刻み（2 秒に 4 回）だけ起きる")
    XCTAssertEqual(unfocused, 0, "焦点の無い面は起きない")
  }

  private func wakes(_ surface: MetalTextSurface) -> Int {
    let id = surface.placed.id
    let drawn = RenderThread.shared.performAndWait { $0.place(id)?.recorder.drawnCount ?? 0 }
    return driver.ticks(id) + drawn
  }

  func typeKeys(
    _ surface: MetalTextSurface, count: Int, interval: Double,
    stroke: @escaping @MainActor (MetalTextSurface, Int) -> Void
  ) -> (cpu: [Double], wall: [Double]) {
    let done = DispatchSemaphore(value: 0)
    let target = Transfer(value: surface)
    let durations = OSAllocatedUnfairLock(initialState: [(cpu: Double, wall: Double)]())
    var generator = SplitMix(seed: UInt64(count) &* 7919 &+ UInt64(interval * 1000))
    let offsets = (0..<count).map { k in
      Double(k) * interval + Double.random(in: 0..<HeadlessDriver.period, using: &generator)
    }
    let thread = Thread {
      let start = CACurrentMediaTime()
      for (k, offset) in offsets.enumerated() {
        while CACurrentMediaTime() < start + offset { usleep(200) }
        let time = CACurrentMediaTime()
        DispatchQueue.main.async {
          MainActor.assumeIsolated {
            let began = (clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID), CACurrentMediaTime())
            target.value.input(keystroke: time) { stroke(target.value, k) }
            let cpu = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began.0) / 1e9
            let wall = CACurrentMediaTime() - began.1
            durations.withLock { $0.append((cpu, wall)) }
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
    let measured = durations.withLock { $0 }
    return (measured.map(\.cpu).sorted(), measured.map(\.wall).sorted())
  }

  static func ms(_ milliseconds: Double) -> String {
    String(format: "%.2fms", milliseconds)
  }
}
