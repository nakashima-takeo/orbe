import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import OrbeEditorEngine

@MainActor
final class RenderLoopTests: EngineTestCase {
  private var driver: HeadlessDriver!

  override func setUpWithError() throws {
    try super.setUpWithError()
    driver = HeadlessDriver()
    driver.start()
    waitForPipelines()
  }

  override func tearDownWithError() throws {
    driver?.stop()
    try super.tearDownWithError()
  }

  private let text = (0..<200).map { String(format: "line %03d", $0) }.joined(separator: "\n")

  func testDrawsOnceAfterAChangeAndStopsAgain() throws {
    let opened = try open(text)
    let surface = opened.surface
    surface.placeStateDidChange(size: CGSize(width: 800, height: 600), scale: 2, visible: true)
    let target = driver.bind(surface.placed.id)
    waitUntilPaused(surface)
    let first = target.acquired
    XCTAssertGreaterThan(first, 0, "結んだら描く")
    XCTAssertTrue(staysStopped(surface, for: 0.2), "止まっている間は刻みが来ない")

    surface.setIndentation(Indentation(unit: 2, usesTabs: false))
    surface.flush()
    waitUntilPaused(surface)
    XCTAssertEqual(
      target.acquired, first + 1,
      "変わったコマだけ描く。testInvisibleSurfaceDoesNotDraw の「起こされても見えていなければ描かない」"
        + "の対で、これが待たずに成り立たなくなったら、そのテストが確かめる時点も成り立たない")
  }

  func testTheThumbFadesAfterScrollingAndThenTheLoopStops() throws {
    let opened = try open(text)
    let surface = opened.surface
    surface.placeStateDidChange(size: CGSize(width: 800, height: 600), scale: 2, visible: true)
    driver.bind(surface.placed.id)
    waitUntilPaused(surface)
    surface.placed.scroll(
      ScrollInput(timestamp: CACurrentMediaTime(), delta: SIMD2(0, -1), precise: false))
    waitUntilPaused(surface)
    XCTAssertNotNil(blinkWake(surface), "つまみが消え始める時刻に起きるタイマー")
    waitUntil(3) { blinkWake(surface) == nil && driver.isPaused(surface.placed.id) }
    XCTAssertNil(blinkWake(surface), "消え終わったらタイマーは無い")
    XCTAssertTrue(staysStopped(surface, for: 0.3), "消え終わった後は起きない")
  }

  func testHidingRightAfterScrollingDoesNotWakeForTheFade() throws {
    let opened = try open(text)
    let surface = opened.surface
    surface.placeStateDidChange(size: CGSize(width: 800, height: 600), scale: 2, visible: true)
    driver.bind(surface.placed.id)
    waitUntilPaused(surface)
    surface.placed.scroll(
      ScrollInput(timestamp: CACurrentMediaTime(), delta: SIMD2(0, -1), precise: false))
    waitUntilPaused(surface)
    XCTAssertNotNil(blinkWake(surface), "前提: つまみが消え始める時刻に起きるタイマー")
    surface.placeStateDidChange(size: CGSize(width: 800, height: 600), scale: 2, visible: false)
    surface.flush()
    waitUntilPaused(surface)
    XCTAssertNil(blinkWake(surface), "隠れた面はタイマーを置かない")
    XCTAssertTrue(
      staysStopped(surface, for: Self.overviewStyle().hideDelay), "消え始める時刻を過ぎても起きない")
  }

  func testASurfaceMovedWhileItsThumbFadesLetsTheThumbsStackStop() throws {
    let opened = try open(text)
    let surface = opened.surface
    surface.placeStateDidChange(size: CGSize(width: 800, height: 600), scale: 2, visible: true)
    driver.bind(surface.placed.id)
    waitUntilPaused(surface)
    surface.placed.scroll(
      ScrollInput(timestamp: CACurrentMediaTime(), delta: SIMD2(0, -1), precise: false))
    waitUntilPaused(surface)
    XCTAssertNotNil(blinkWake(surface), "前提: 面のつまみが消え始める時刻に起きるタイマー")
    let thumbs = MetalSurfaceStack(style: Self.style(), overview: .thumbs)
    thumbs.viewStateDidChange(
      size: CGSize(width: 800, height: 600), scale: 2, space: FrameMaterial.defaultSpace,
      visible: true)
    transactMetalTextSurfaces {
      opened.stack.setSections([], layout: StackLayout())
      surface.setPresentation(SurfacePresentation(showsMinimap: false), rows: SurfaceRows())
      thumbs.setSections([StackSection(id: 0, body: .surface(surface))], layout: StackLayout())
    }
    driver.bind(surface.placed.id)
    XCTAssertTrue(
      staysStopped(surface, for: Self.overviewStyle().hideDelay + 0.3), "移した先の並びは止まる")
  }

  func testOpeningADocumentWithALongLineDoesNotShowTheThumb() throws {
    let opened = try open(String(repeating: "x", count: 400) + "\n" + text, wraps: false)
    let surface = opened.surface
    surface.placeStateDidChange(size: CGSize(width: 800, height: 600), scale: 2, visible: true)
    driver.bind(surface.placed.id)
    waitUntil(5) { surface.clipsRight }
    XCTAssertTrue(surface.clipsRight, "前提: 長さを測った")
    waitUntilPaused(surface)
    let id = surface.id
    let shown = RenderThread.shared.performAndWait { $0.slot(id)?.motion.thumb.shown }
    XCTAssertEqual(shown, false, "つまみは出ない")
    XCTAssertNil(blinkWake(surface), "消え始めるのを待って起きない")
  }

  func testInvisibleSurfaceDoesNotDraw() throws {
    let opened = try open(text)
    let surface = opened.surface
    let target = driver.bind(surface.placed.id)
    waitUntilPaused(surface)
    XCTAssertEqual(target.acquired, 0)
    surface.setIndentation(Indentation(unit: 2, usesTabs: false))
    waitUntilPaused(surface)
    XCTAssertEqual(target.acquired, 0, "起こされても見えていなければ描かない")
  }

  func testWakingAStoppedSurfaceDrawsAtOnceWhenThereIsTime() throws {
    let opened = try open(text)
    let surface = opened.surface
    surface.placeStateDidChange(size: CGSize(width: 800, height: 600), scale: 2, visible: true)
    for (lead, drawsAtOnce) in [(0.005, true), (0.001, false)] {
      let id = surface.placed.id
      let clock = ManualClock(lead: lead)
      let target = OffscreenTarget(
        device: try XCTUnwrap(RenderThread.device), driver: driver, holds: false)
      RenderThread.shared.perform { $0.bind(id, target: target, clock: clock) }
      surface.flush()
      let stopped = waitUntil(5) {
        RenderThread.shared.performAndWait { renderer in
          renderer.tick(id, target: CACurrentMediaTime() + lead)
          return clock.isPaused && target.acquired == target.settled
        }
      }
      XCTAssertTrue(stopped, "前提: 描いてから止まっている")
      let before = target.acquired
      surface.setIndentation(Indentation(unit: before % 2 == 0 ? 2 : 4, usesTabs: false))
      surface.flush()
      let (after, paused) = RenderThread.shared.performAndWait { _ in
        (target.acquired, clock.isPaused)
      }
      XCTAssertEqual(after, drawsAtOnce ? before + 1 : before, "残り \(lead)s")
      XCTAssertFalse(paused, "刻みは再開する")
    }
  }

  func testOnlyFocusedVisibleBlinkingSurfacesWakeForTheBlink() throws {
    let opened = try open(text)
    let surface = opened.surface
    surface.placeStateDidChange(size: CGSize(width: 800, height: 600), scale: 2, visible: true)
    surface.updateFocus(true)
    driver.bind(surface.placed.id)
    waitUntilPaused(surface)
    let fire = try XCTUnwrap(blinkWake(surface), "焦点のある面はタイマーを置く")
    let period = HeadlessDriver.period
    let target = fire + period / 2
    XCTAssertEqual(
      target / period, (target / period).rounded(), accuracy: 0.05, "刻みの半刻み前に起きる")
    let caret = surface.drawn.caret
    XCTAssertNotEqual(
      caret.caretVisible(at: target), caret.caretVisible(at: target - period),
      "起きて描く刻みは、点滅が切り替わってから最初の刻み")

    surface.setCaretBlinks(false)
    waitUntilPaused(surface)
    XCTAssertNil(blinkWake(surface), "点滅しなければ置かない")
    XCTAssertTrue(surface.drawn.caret.caretVisible(at: target), "描き続ける")
    surface.setCaretBlinks(true)
    waitUntilPaused(surface)
    XCTAssertNotNil(blinkWake(surface))

    surface.updateFocus(false)
    waitUntilPaused(surface)
    XCTAssertNil(blinkWake(surface), "焦点が無ければ置かない")
    surface.updateFocus(true)
    surface.placeStateDidChange(size: CGSize(width: 800, height: 600), scale: 2, visible: false)
    waitUntilPaused(surface)
    XCTAssertNil(blinkWake(surface), "見えていなければ置かない")
  }

  private func blinkWake(_ surface: MetalTextSurface) -> Double? {
    let id = surface.placed.id
    return RenderThread.shared.performAndWait { renderer in
      renderer.place(id)?.blinkTimer.map {
        CFRunLoopTimerGetNextFireDate($0) - CFAbsoluteTimeGetCurrent() + CACurrentMediaTime()
      }
    }
  }

  func testTheRenderThreadRunsUnderTheFramesTimeConstraint() throws {
    let opened = try open(text)
    let surface = opened.surface
    surface.placeStateDidChange(size: CGSize(width: 800, height: 600), scale: 2, visible: true)
    driver.bind(surface.placed.id)
    waitUntilPaused(surface)
    let policy = try XCTUnwrap(
      RenderThread.shared.performAndWait { _ in Self.timeConstraint() }, "時間制約つき")
    XCTAssertEqual(policy.period, HeadlessDriver.period, accuracy: 1e-6)
    XCTAssertGreaterThanOrEqual(policy.computation, 0.002 - 1e-6, "刻みごとに 2ms の計算")
    XCTAssertEqual(
      policy.constraint, HeadlessDriver.period - 0.001, accuracy: 1e-6, "起きてから刻み − 1ms 以内")
  }

  func testZoneImagesBeyondTheAtlasStillLetTheLoopStop() throws {
    let opened = try open(text)
    let surface = opened.surface
    surface.setPresentation(SurfacePresentation(showsMinimap: false), rows: SurfaceRows())
    surface.placeStateDidChange(size: CGSize(width: 800, height: 600), scale: 2, visible: true)
    let images = (0...(4 * ImageAtlas.maximumPages)).map { i -> ZoneElement in
      let side = CGFloat(ImageAtlas.maximumSide - 2 * i) / surface.scale
      return .image(
        ZoneImage(frame: CGRect(x: 0, y: 0, width: side, height: side), image: ThreadZone.glyph))
    }
    let zone = PictureZone { _ in ZonePicture.single(height: 300, elements: images) }
    surface.setRows(SurfaceRows(insertions: [RowInsertion(line: 2, content: .zone(zone))]))
    driver.bind(surface.placed.id)
    waitUntilPaused(surface)
  }

  private struct TimeConstraint {
    var period: Double
    var computation: Double
    var constraint: Double
  }

  private nonisolated static func timeConstraint() -> TimeConstraint? {
    var policy = thread_time_constraint_policy_data_t()
    var count = mach_msg_type_number_t(
      MemoryLayout<thread_time_constraint_policy_data_t>.size / MemoryLayout<integer_t>.size)
    var isDefault: boolean_t = 0
    let result = withUnsafeMutablePointer(to: &policy) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        thread_policy_get(
          mach_thread_self(), thread_policy_flavor_t(THREAD_TIME_CONSTRAINT_POLICY), $0, &count,
          &isDefault)
      }
    }
    guard result == KERN_SUCCESS, isDefault == 0 else { return nil }
    var timebase = mach_timebase_info_data_t()
    mach_timebase_info(&timebase)
    func seconds(_ ticks: UInt32) -> Double {
      Double(ticks) * Double(timebase.numer) / Double(timebase.denom) / 1e9
    }
    return TimeConstraint(
      period: seconds(policy.period), computation: seconds(policy.computation),
      constraint: seconds(policy.constraint))
  }

  private func waitUntilPaused(
    _ surface: MetalTextSurface, file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertTrue(driver.waitUntilStopped(surface), "刻みが止まる", file: file, line: line)
  }

  private func staysStopped(_ surface: MetalTextSurface, for seconds: TimeInterval) -> Bool {
    guard driver.waitUntilStopped(surface) else { return false }
    let id = surface.placed.id
    let ticks = driver.ticks(id)
    return holds(for: seconds) { driver.isPaused(id) && driver.ticks(id) == ticks }
  }
}
