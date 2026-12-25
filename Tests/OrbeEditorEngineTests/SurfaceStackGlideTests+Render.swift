import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import OrbeEditorEngine

extension SurfaceStackGlideTests {
  func testRenderThreadAdvancesGlideUpdatesVisibleSectionsAndStopsTheLoop() throws {
    let driver = HeadlessDriver()
    driver.start()
    defer { driver.stop() }
    waitForPipelines()

    let glided = try makeStack()
    let stack = glided.stack
    let short = ScrollGlide(
      duration: 0.08, control1: CGPoint(x: 0.2, y: 0), control2: CGPoint(x: 0, y: 1))
    stack.viewStateDidChange(
      size: CGSize(width: 800, height: 600), scale: 2, space: FrameMaterial.defaultSpace,
      visible: true)
    stack.flush()
    driver.bind(stack.place.id)
    XCTAssertTrue(waitUntil(5) { driver.isPaused(stack.place.id) }, "前提: 初期描画で止まる")
    XCTAssertFalse(stack.visibleSections.contains("b"))

    stack.scroll(toSection: "b", motion: .smooth(short))
    stack.flush()
    XCTAssertTrue(
      waitUntil(5) {
        driver.isPaused(stack.place.id) && stack.visibleSections.contains("b")
          && stack.glideTarget == nil
      }, "着地後に刻みが止まり、visibleSections 更新と glideTarget 解放が完了する")
    XCTAssertEqual(stack.position.y, 2200, accuracy: 0.001)
  }

  func testSettlingOnTheFirstFrameStillNotifiesMainToUpdateVisibleSections() throws {
    let driver = HeadlessDriver()
    driver.start()
    defer { driver.stop() }
    waitForPipelines()

    let glided = try makeStack()
    let stack = glided.stack
    let delegate = GlideSectionRecorder()
    stack.delegate = delegate
    stack.viewStateDidChange(
      size: CGSize(width: 800, height: 600), scale: 2, space: FrameMaterial.defaultSpace,
      visible: true)
    stack.flush()
    let clock = ManualClock(lead: 0)
    let target = OffscreenTarget(
      device: try XCTUnwrap(RenderThread.device), driver: driver, holds: false)
    let id = stack.place.id
    RenderThread.shared.performAndWait { $0.bind(id, target: target, clock: clock) }
    RenderThread.shared.performAndWait { $0.tick(id, target: CACurrentMediaTime()) }
    XCTAssertTrue(waitUntil(5) { target.acquired == target.settled })

    stack.scroll(toSection: "b", motion: .smooth(glide))
    stack.flush()
    XCTAssertTrue(stack.visibleSections.contains("gap"), "前提: 開始直後は手前の gap が見えている")
    let beforeChanges = delegate.sectionChanges

    RenderThread.shared.performAndWait { $0.tick(id, target: CACurrentMediaTime() + 1.0) }
    XCTAssertTrue(
      waitUntil(5) {
        delegate.sectionChanges > beforeChanges && stack.visibleSections == ["b"]
          && stack.glideTarget == nil
      }, "1 コマ目即 settle でも place.notify() で visibleSections が着地位置へ更新される")
  }

  func testNoOpFlushPrunesCompletedGlideTarget() throws {
    let stack = try makeStack().stack
    let tiny = ScrollGlide(
      duration: 0.02, control1: CGPoint(x: 0.2, y: 0), control2: CGPoint(x: 0, y: 1))
    stack.scroll(toSection: "b", motion: .smooth(tiny))
    stack.flush()
    XCTAssertNotNil(stack.glideTarget, "前提: glideTarget を保持している")
    XCTAssertTrue(waitUntil(2) { !stack.place.scroll.isGliding(at: CACurrentMediaTime()) })
    stack.flush()
    XCTAssertNil(stack.glideTarget, "変更なし flush() で着地済み glideTarget が掃除される")
  }

  func testIsGlidingAndStackDidEndGlideOnUnchangedFinalFrameAndInterrupts() throws {
    let driver = HeadlessDriver()
    driver.start()
    defer { driver.stop() }
    waitForPipelines()

    let glided = try makeStack()
    let stack = glided.stack
    let delegate = GlideSectionRecorder()
    stack.delegate = delegate
    stack.viewStateDidChange(
      size: CGSize(width: 800, height: 600), scale: 2, space: FrameMaterial.defaultSpace,
      visible: true)
    stack.flush()
    let clock = ManualClock(lead: 0)
    let target = OffscreenTarget(
      device: try XCTUnwrap(RenderThread.device), driver: driver, holds: false)
    let id = stack.place.id
    RenderThread.shared.performAndWait { $0.bind(id, target: target, clock: clock) }
    RenderThread.shared.performAndWait { $0.tick(id, target: CACurrentMediaTime()) }
    XCTAssertTrue(waitUntil(5) { target.acquired == target.settled })
    XCTAssertFalse(stack.isGliding)

    stack.scroll(toSection: "b", motion: .smooth(glide))
    XCTAssertTrue(stack.isGliding, "flush 前の予約中も isGliding == true")
    stack.stopGlide()
    XCTAssertFalse(stack.isGliding, "stopGlide 後は isGliding == false")
    XCTAssertEqual(delegate.glideEnds, 1, "未 flush 予約の中断で stackDidEndGlide が 1 回発火する")

    stack.scroll(toSection: "b", motion: .smooth(glide))
    stack.flush()
    XCTAssertTrue(stack.isGliding, "flush 後の進行中は isGliding == true")
    stack.stopGlide()
    XCTAssertFalse(stack.isGliding)
    XCTAssertEqual(delegate.glideEnds, 2, "進行中の stopGlide で stackDidEndGlide が 1 回発火する")

    stack.scroll(toSection: "lead", motion: .instant)
    stack.flush()
    stack.scroll(toSection: "b", motion: .smooth(glide))
    stack.flush()
    XCTAssertTrue(stack.isGliding)
    stack.place.scroll(
      ScrollInput(timestamp: CACurrentMediaTime(), delta: SIMD2(0, -1), precise: false))
    XCTAssertFalse(stack.isGliding)
    XCTAssertEqual(delegate.glideEnds, 3, "利用者スクロール中断で stackDidEndGlide が 1 回発火する")

    stack.placePosition(SIMD2(0, 2250))
    stack.flush()
    stack.scroll(toSection: "b", motion: .smooth(glide))
    stack.flush()
    XCTAssertTrue(stack.isGliding)
    let beforeSections = delegate.sectionChanges
    RenderThread.shared.performAndWait { $0.tick(id, target: CACurrentMediaTime() + 1.0) }
    XCTAssertTrue(
      waitUntil(5) { delegate.glideEnds == 4 && !stack.isGliding },
      "最終コマで visibleSections/nearbySections が不変でも stackDidEndGlide が発火する")
    XCTAssertEqual(
      delegate.sectionChanges, beforeSections,
      "前提: 最終コマで stackDidChangeSections は発火していない")
  }
}

@MainActor
private final class GlideSectionRecorder: SurfaceStackDelegate {
  private(set) var sectionChanges = 0
  private(set) var glideEnds = 0

  func stackDidChangeSections(_ stack: any SurfaceStack) { sectionChanges += 1 }
  func stackDidChangeKeySurface(_ stack: any SurfaceStack) {}
  func stackDidReceiveUserInput(_ stack: any SurfaceStack) {}
  func stack(_ stack: any SurfaceStack, didDragDividerToLeft left: CGFloat) {}
  func stackDidDoubleClickDivider(_ stack: any SurfaceStack) {}
  func stackDidEndGlide(_ stack: any SurfaceStack) { glideEnds += 1 }
}
