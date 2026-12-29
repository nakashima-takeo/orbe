import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import OrbeEditorEngine

@MainActor
final class SurfaceRightColumnTests: EngineTestCase {
  func testTheRightColumnIsTheMinimapThenTheScrollbar() throws {
    let wide = try open(rows(10), size: CGSize(width: 2400, height: 400)).surface.surfaceLayout
    XCTAssertEqual(wide.verticalScrollbar.width, 14)
    XCTAssertEqual(wide.verticalScrollbar.maxX, 2400)
    XCTAssertEqual(wide.minimap.maxX, wide.verticalScrollbar.minX)
    XCTAssertEqual(wide.text.maxX, wide.minimap.minX)
    XCTAssertEqual(wide.minimap.width, 120, "広い面では上限で止まる")

    let size = CGSize(width: 500, height: 400)
    let few = try open(rows(10), size: size, waitForColors: false).surface.surfaceLayout
    let many = try open(rows(10_000), size: size, waitForColors: false).surface.surfaceLayout
    XCTAssertLessThan(few.minimap.width, 120, "狭い面では細くなる")
    XCTAssertGreaterThan(many.column, few.column, "前提: 行番号の列が広い")
    XCTAssertLessThan(many.minimap.width, few.minimap.width, "行番号の列が広いほど細くなる")
    XCTAssertEqual(many.text.maxX, many.minimap.minX)
  }

  func testWheelOverTheOverviewScrollsTheText() throws {
    let opened = try hosted(rows(400))
    let view = opened.surface.placed.view
    let layout = opened.surface.surfaceLayout
    let event = try XCTUnwrap(
      CGEvent(
        scrollWheelEvent2Source: SyntheticInput.source, units: .pixel, wheelCount: 1, wheel1: -90,
        wheel2: 0,
        wheel3: 0))
    for point in [
      CGPoint(x: layout.minimap.midX, y: 200), CGPoint(x: layout.verticalScrollbar.midX, y: 200),
    ] {
      let target = try XCTUnwrap(view.hitTest(view.convert(point, to: view.superview)))
      XCTAssertTrue(target !== view, "前提: \(point) は俯瞰の子 view が当たる")
      let before = opened.surface.viewportLines.first
      target.scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: event)))
      XCTAssertEqual(opened.surface.viewportLines.first, before + 5, accuracy: 1e-9, "\(point)")
    }
  }
}
