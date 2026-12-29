import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest
import os

@testable import OrbeEditorEngine

@MainActor
final class FramePerfTests: EngineTestCase {
  var driver: HeadlessDriver!
  var load: Timer?
  var pointerWindows: [PointerWindow] = []
  var sideStacks: [MetalSurfaceStack] = []

  override func setUpWithError() throws {
    try super.setUpWithError()
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment["ORBE_EDITOR_PERF"] == "1", "ORBE_EDITOR_PERF=1 で走る")
    driver = HeadlessDriver()
    driver.start()
  }

  override func tearDownWithError() throws {
    load?.invalidate()
    for window in pointerWindows { window.contentView = nil }
    pointerWindows = []
    sideStacks = []
    driver?.stop()
    try super.tearDownWithError()
  }

  func testDocumentSizeDoesNotChangeTheFrameCost() throws {
    let small = try measure(label: "200KB", text: Self.swiftSource(bytes: 200_000))
    let large = try measure(label: "1MB", text: Self.swiftSource(bytes: 1_000_000))
    print("PERF-FRAMES 1MB/200KB cpu p50", String(format: "%.2f", large / small))
    XCTAssertLessThanOrEqual(large, small * 2, "1MB の 1 コマの CPU の中央値は 200KB の 2 倍以内")
  }

  func testLongLines() throws {
    _ = try measure(
      label: "long-lines", text: Self.longLines(count: 300, length: 12_000),
      frameLimit: HeadlessDriver.period * 1000, gatesLateCommits: false)
  }

  func testOneStuckSurfaceDoesNotStallAnother() throws {
    let text = Self.swiftSource(bytes: 200_000)
    let a = try attach(text)
    let b = try attach(text, holdsPresents: true)
    reset(a.surface)
    runDrag([a.surface, b.surface], seconds: 2, speed: 2400)
    let totals = self.totals(a.surface)
    let stuck = self.totals(b.surface)
    let expected = Int(2 / HeadlessDriver.period)
    print(
      "PERF-FRAMES two-surfaces frames \(totals.cpu.count)/\(expected) late-commits \(totals.lateCommits)"
        + " skipped \(totals.skipped) late-presents \(totals.latePresents) stuck-skipped \(stuck.skipped)"
    )
    XCTAssertGreaterThan(stuck.skipped, 0, "前提: 詰まった面はコマを飛ばしている")
    XCTAssertGreaterThanOrEqual(
      totals.cpu.count, expected * 95 / 100, "詰まっていない面は刻みごとに描き続ける")
    XCTAssertEqual(totals.lateCommits, 0, "描画スレッドは刻みに間に合う")
  }

  func measure(
    label: String, text: String, frameLimit: Double = 2,
    gatesLateCommits: Bool = true, pointer: CGPoint? = nil, prepare: (Opened) -> Void = { _ in }
  ) throws -> Double {
    let opened = try attach(text, pointer: pointer)
    prepare(opened)
    waitUntilIdle(opened.surface)
    let surface = opened.surface
    print("PERF-FRAMES", label, "lines", opened.document.text.lineCount)
    var median = 0.0
    for loaded in [false, true] {
      let name = loaded ? "main-load" : "no-load"
      if loaded { startLoad() }
      reset(surface)
      let main = (runDrag([surface], seconds: 3, speed: 2400) + runFlick(surface, peak: 6000))
        .sorted()
      waitUntilIdle(surface)
      let scrolled = totals(surface)
      report(label, name, scrolled, frameLimit: frameLimit, gatesLateCommits: gatesLateCommits)
      print(
        "PERF-FRAMES", label, name, "scroll event main CPU p50", Self.ms(Self.quantile(main, 0.5)),
        "p99", Self.ms(Self.quantile(main, 0.99)))
      if !loaded { median = Self.quantile(scrolled.cpu.sorted(), 0.5) }
      surface.scroll(toFirstLine: 0)
      waitUntilIdle(surface)
      reset(surface)
      runPull(surface)
      waitUntilIdle(surface)
      report(
        label, "\(name) pull", totals(surface), frameLimit: frameLimit,
        gatesLateCommits: gatesLateCommits)
      load?.invalidate()
      load = nil
    }
    let ticks = driver.ticks(surface.placed.id)
    RunLoop.main.run(until: Date().addingTimeInterval(1))
    let wakes = driver.ticks(surface.placed.id) - ticks
    print("PERF-FRAMES", label, "idle-wakes/s", wakes)
    XCTAssertEqual(wakes, 0, "止まっている間は描画スレッドを起こさない")
    return median
  }

  func attach(
    _ text: String, holdsPresents: Bool = false, pointer: CGPoint? = nil,
    size: CGSize = CGSize(width: 800, height: 600)
  ) throws -> Opened {
    let opened = try open(text, size: size, waitForColors: true)
    if let pointer {
      let window = PointerWindow(
        contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless],
        backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.answersAsKey = true
      window.contentView = opened.surface.placed.view
      window.pointer = opened.surface.placed.view.convert(pointer, to: nil)
      pointerWindows.append(window)
    }
    opened.surface.placeStateDidChange(size: size, scale: 2, visible: true)
    driver.bind(opened.surface.placed.id, holdsPresents: holdsPresents)
    let id = opened.surface.placed.id
    RenderThread.shared.performAndWait { $0.place(id)?.recorder.keepsTotals = true }
    waitUntilIdle(opened.surface)
    return opened
  }

  func reset(_ surface: MetalTextSurface) {
    let id = surface.placed.id
    RenderThread.shared.performAndWait { renderer in
      renderer.place(id)?.recorder.flush()
      renderer.place(id)?.recorder.resetTotals()
    }
  }

  func totals(_ surface: MetalTextSurface) -> FrameRecorder.Totals {
    let id = surface.placed.id
    return RenderThread.shared.performAndWait { renderer in
      renderer.place(id)?.recorder.flush()
      return renderer.place(id)?.recorder.totals ?? FrameRecorder.Totals()
    }
  }

  func startLoad() {
    let timer = Timer(timeInterval: 0.033, repeats: true) { _ in
      let end = CACurrentMediaTime() + 0.025
      while CACurrentMediaTime() < end {}
    }
    RunLoop.main.add(timer, forMode: .common)
    load = timer
  }

  struct Planned: Sendable {
    var at: Double
    var phase: ScrollInput.Phase = .none
    var momentum: ScrollInput.Phase = .none
    var dx: Double = 0
    var dy: Double = 0
  }

  @discardableResult
  func runDrag(_ surfaces: [MetalTextSurface], seconds: Double, speed: Double) -> [Double] {
    let step = 0.0057
    var inputs = [Planned(at: 0, phase: .began)]
    for k in 1...Int(seconds / step) {
      inputs.append(Planned(at: Double(k) * step, phase: .changed, dy: -speed * step))
    }
    inputs.append(Planned(at: seconds + step, phase: .ended))
    return feed(surfaces, inputs)
  }

  @discardableResult
  func runFlick(_ surface: MetalTextSurface, peak: Double) -> [Double] {
    let step = 0.0057
    var inputs = [Planned(at: 0, phase: .began)]
    let ramp = Int(0.08 / step)
    for k in 1...ramp {
      inputs.append(
        Planned(
          at: Double(k) * step, phase: .changed, dy: -peak * Double(k) / Double(ramp) * step))
    }
    var t = Double(ramp + 1) * step
    inputs.append(Planned(at: t, phase: .ended))
    var d = -peak * step
    inputs.append(Planned(at: t, momentum: .began, dy: d))
    while abs(d) > 0.5 {
      t += step
      d *= 0.95
      inputs.append(Planned(at: t, momentum: .changed, dy: d))
    }
    inputs.append(Planned(at: t + step, momentum: .ended))
    return feed([surface], inputs)
  }

  func runPull(_ surface: MetalTextSurface) {
    let step = 0.0057
    var inputs = [Planned(at: 0, phase: .began)]
    for k in 1...Int(0.4 / step) {
      inputs.append(Planned(at: Double(k) * step, phase: .changed, dy: 1500 * step))
    }
    inputs.append(Planned(at: 0.4 + step, phase: .ended))
    feed([surface], inputs)
  }

  @discardableResult
  func feed(_ surfaces: [MetalTextSurface], _ inputs: [Planned]) -> [Double] {
    let done = DispatchSemaphore(value: 0)
    let targets = surfaces.map { Transfer(value: $0) }
    let durations = OSAllocatedUnfairLock(initialState: [Double]())
    let thread = Thread {
      let start = CACurrentMediaTime()
      for input in inputs {
        while CACurrentMediaTime() < start + input.at { usleep(200) }
        let event = ScrollInput(
          timestamp: CACurrentMediaTime(), delta: SIMD2(input.dx, input.dy), precise: true,
          phase: input.phase, momentum: input.momentum)
        DispatchQueue.main.async {
          MainActor.assumeIsolated {
            let began = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            for target in targets { target.value.placed.scroll(event) }
            let cpu = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - began) / 1e9
            durations.withLock { $0.append(cpu) }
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

  func waitUntilIdle(_ surface: MetalTextSurface) {
    let deadline = Date().addingTimeInterval(10)
    let id = surface.id
    let placeID = surface.placed.id
    let fading = {
      RenderThread.shared.performAndWait { renderer in
        [renderer.slot(id)?.motion, renderer.place(placeID)?.motion].compactMap { $0 }
          .contains { $0.animating || $0.wakeAt != nil }
      }
    }
    while !driver.isPaused(surface.placed.id) || fading(), Date() < deadline {
      RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    }
    RunLoop.main.run(until: Date().addingTimeInterval(0.4))
  }

  static func quantile(_ sorted: [Double], _ q: Double) -> Double {
    sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(Double(sorted.count) * q))] * 1000
  }

  func report(
    _ label: String, _ name: String, _ totals: FrameRecorder.Totals, frameLimit: Double = 2,
    gatesLateCommits: Bool = true
  ) {
    let cpu = totals.cpu.sorted()
    let steady = totals.steadyCPU.sorted()
    let summaries = totals.gestures.compactMap { gesture in
      FrameRecorder.summary(gesture, period: HeadlessDriver.period).map { (gesture, $0) }
    }
    print(
      "PERF-FRAMES", label, name, "frames", cpu.count, "cpu p50",
      String(format: "%.2f", Self.quantile(cpu, 0.5)), "p99",
      String(format: "%.2f", Self.quantile(cpu, 0.99)), "max",
      String(format: "%.2f", (cpu.last ?? 0) * 1000), "steady p99",
      String(format: "%.2f", Self.quantile(steady, 0.99)), "late-commits", totals.lateCommits,
      "/ skipped \(totals.skipped) late-presents \(totals.latePresents)（前のコマの GPU・合成の遅れ）")
    for (index, (gesture, summary)) in summaries.enumerated() {
      let first = (gesture.latencies.first ?? 0) * 1000
      print(
        "PERF-FRAMES", label, name, "gesture", index + 1, summary.description,
        String(format: "/ first event→present %.1fms", first))
    }
    XCTAssertLessThan(
      Self.quantile(steady, 0.99), 2, "\(label) \(name): 行を組まないコマの CPU の p99 は 2ms 未満")
    XCTAssertLessThan(
      Self.quantile(cpu, 0.99), frameLimit,
      "\(label) \(name): 1 コマの CPU の p99 は \(frameLimit)ms 未満")
    if gatesLateCommits {
      XCTAssertEqual(totals.lateCommits, 0, "\(label) \(name): 描画スレッド自身は落とさない")
    }
  }

  static func swiftSource(bytes: Int) -> String {
    let unit = """
      struct Item {
        let name: String
        var offset: Int = 0  // counter
        func render(into buffer: inout [String]) {
          buffer.append("\\(name): \\(offset)")
        }
      }

      """
    var text = ""
    var k = 0
    while text.utf8.count < bytes {
      k += 1
      text += unit.replacingOccurrences(of: "Item", with: "Item\(k)")
    }
    return text
  }

  static func longLines(count: Int, length: Int) -> String {
    (0..<count).map { row in
      var line = "let row\(row) = ["
      var k = 0
      while line.utf16.count < length {
        line += "\"item\(k)\", \(k * 7), "
        k += 1
      }
      return line + "]\n"
    }.joined()
  }
}
