import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import OrbeEditorEngine

/// 描画スレッドと連携したなめらかな送り——刻みの進行・着地時の刻み停止と `visibleSections` 更新・1 コマ目即着地時の
/// 通知・変更なし `flush()` での `pruneGlideTarget`。
extension SurfaceStackGlideTests {
  /// `HeadlessDriver` 上でなめらかな送りが進行し、着地で刻みが止まり、main の `visibleSections` と `glideTarget` が更新される。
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

  /// 1 コマ目が終了時刻以降に描かれて即 `settle` しても、`frame.settled` で main へ通知され `visibleSections` が着地位置へ更新される。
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
    // 初期描画を 1 コマ進めて静止させる。
    RenderThread.shared.performAndWait { $0.tick(id, target: CACurrentMediaTime()) }
    XCTAssertTrue(waitUntil(5) { target.acquired == target.settled })
    let beforeChanges = delegate.sectionChanges

    // b へのなめらかな送りを開始する（開始直後の位置は手前 1 画面 y=1600 付近なので gap と mid が見えている）。
    stack.scroll(toSection: "b", motion: .smooth(glide))
    stack.flush()
    XCTAssertTrue(stack.visibleSections.contains("gap"), "前提: 開始直後は手前の gap が見えている")

    // 1 コマ目を終了時刻（start + 0.24s）以降で描き即 settle させる。
    RenderThread.shared.performAndWait { $0.tick(id, target: CACurrentMediaTime() + 1.0) }
    XCTAssertTrue(
      waitUntil(5) {
        delegate.sectionChanges > beforeChanges && stack.visibleSections == ["b"]
          && stack.glideTarget == nil
      }, "1 コマ目即 settle でも place.notify() で visibleSections が着地位置へ更新される")
  }

  /// 描画スレッド未接続のまま glide が時間切れになった後の変更なし `flush()` で `glideTarget` が掃除される。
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
}

@MainActor
private final class GlideSectionRecorder: SurfaceStackDelegate {
  private(set) var sectionChanges = 0

  func stackDidChangeSections(_ stack: any SurfaceStack) { sectionChanges += 1 }
  func stackDidChangeKeySurface(_ stack: any SurfaceStack) {}
  func stackDidReceiveUserInput(_ stack: any SurfaceStack) {}
  func stack(_ stack: any SurfaceStack, didDragDividerToLeft left: CGFloat) {}
  func stackDidDoubleClickDivider(_ stack: any SurfaceStack) {}
}
