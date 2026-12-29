import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import OrbeEditorEngine

@MainActor
final class SurfaceThumbTests: EngineTestCase {
  private func verticalThumb(_ opened: Opened, at time: Double) throws -> [Int] {
    try pixelShot(opened, at: time).rgb(opened.surface.surfaceLayout.verticalScrollbar.midX, 10)
  }

  func testTheThumbShowsWhenTheScrollStateChanges() throws {
    let opened = try hosted(String(repeating: "x", count: 400) + "\n" + rows(1000), wraps: false)
    let surface = opened.surface
    var now = CACurrentMediaTime()
    XCTAssertEqual(try verticalThumb(opened, at: now), [0, 0, 0], "前提: 開いた直後は隠れる")
    let rope = opened.document.text
    surface.selectedRange = NSRange(location: rope.lineStart(3), length: 0)
    let shows = { (label: String, change: () -> Void) throws in
      change()
      XCTAssertNotEqual(try self.verticalThumb(opened, at: now), [0, 0, 0], "\(label) で現れる")
      now += 0.6
      XCTAssertEqual(
        try self.verticalThumb(opened, at: now), [0, 0, 0],
        "\(label) の後、止まれば消える。testReleasingADragOutsideTheBodyHidesTheThumb の"
          + "「ドラッグ中は外でも、止まって 500ms を過ぎても見える」の対で、これが待たずに成り立たなくなったら、そのテストが確かめる時点も成り立たない")
    }
    try shows("面の高さ") {
      surface.placeStateDidChange(size: CGSize(width: 800, height: 300), scale: 2, visible: false)
    }
    try shows("面の幅") {
      surface.placeStateDidChange(size: CGSize(width: 700, height: 300), scale: 2, visible: false)
    }
    try shows("改行") { surface.placed.view.doCommand(by: #selector(NSResponder.insertNewline(_:))) }
    type(opened, "a")
    XCTAssertEqual(try verticalThumb(opened, at: now), [0, 0, 0], "行の中の打鍵では出ない")
    try shows("横スクロール") { surface.scroll(toX: 200) }
  }

  func testReleasingADragOutsideTheBodyHidesTheThumb() throws {
    let opened = try hosted(rows(2000))
    let view = opened.surface.placed.view
    let bar = opened.surface.surfaceLayout.verticalScrollbar
    let grab = CGPoint(x: bar.midX, y: 10)
    let outside = CGPoint(x: -50, y: 60)
    let crossing = { (type: NSEvent.EventType, point: CGPoint) throws -> NSEvent in
      try XCTUnwrap(
        NSEvent.enterExitEvent(
          with: type, location: view.convert(point, to: nil), modifierFlags: [],
          timestamp: CACurrentMediaTime(), windowNumber: view.window?.windowNumber ?? 0,
          context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
    }
    var now = CACurrentMediaTime()
    let shown = { () throws -> Bool in
      let shot = try self.pixelShot(opened, at: now)
      return stride(from: CGFloat(5), to: bar.maxY, by: 2).contains { shot.hasInk(bar.midX, $0) }
    }
    view.mouseEntered(with: try crossing(.mouseEntered, grab))
    try mouse(opened, .leftMouseDown, at: grab)
    try mouse(opened, .leftMouseDragged, at: CGPoint(x: grab.x, y: 60))
    XCTAssertGreaterThan(opened.surface.viewportLines.first, 0, "前提: ドラッグで動いた")
    XCTAssertTrue(try shown())
    view.mouseExited(with: try crossing(.mouseExited, outside))
    now += 0.6
    XCTAssertTrue(try shown(), "ドラッグ中は外でも、止まって 500ms を過ぎても見える")
    try mouse(opened, .leftMouseDragged, at: CGPoint(x: outside.x, y: 80))
    XCTAssertTrue(try shown())
    try mouse(opened, .leftMouseUp, at: CGPoint(x: outside.x, y: 80))
    XCTAssertFalse(try shown(), "外で離せば、動いた直後でもすぐ消える")
  }

  func testReleasingASliderDragOutsideTheMinimapHidesTheSlider() throws {
    let opened = try hosted(rows(2000))
    let view = opened.surface.placed.view
    let minimap = opened.surface.surfaceLayout.minimap
    let placement = try XCTUnwrap(opened.surface.placementBox.read())
    let grab = CGPoint(x: minimap.maxX - 4, y: placement.sliderTop + placement.sliderHeight / 2)
    let outside = CGPoint(x: -50, y: grab.y)
    let crossing = { (type: NSEvent.EventType, point: CGPoint) throws -> NSEvent in
      try XCTUnwrap(
        NSEvent.enterExitEvent(
          with: type, location: view.convert(point, to: nil), modifierFlags: [],
          timestamp: CACurrentMediaTime(), windowNumber: view.window?.windowNumber ?? 0,
          context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
    }
    let shown = { () throws -> Bool in
      let shot = try self.pixelShot(opened)
      let slider = try XCTUnwrap(opened.surface.placementBox.read())
      return shot.hasInk(minimap.maxX - 2, slider.sliderTop + 1)
    }
    XCTAssertFalse(try shown(), "前提: 普段は隠れる")
    view.mouseEntered(with: try crossing(.mouseEntered, grab))
    opened.surface.inputScope { view.overview.pointerMoved(to: grab, inside: true) }
    try mouse(opened, .leftMouseDown, at: grab)
    XCTAssertTrue(try shown(), "掴むと見える")
    view.mouseExited(with: try crossing(.mouseExited, outside))
    try mouse(opened, .leftMouseDragged, at: outside)
    XCTAssertTrue(try shown(), "ドラッグ中は外でも見える")
    try mouse(opened, .leftMouseUp, at: outside)
    XCTAssertFalse(try shown(), "外で離せば消える")
  }

  func testTheHorizontalThumbShowsOnlyWhileTheTextContinuesSideways() throws {
    let opened = try hosted(rows(10, width: 400), wraps: false)
    let bar = opened.surface.surfaceLayout.horizontalScrollbar
    let hover = { (opened: Opened) in
      opened.surface.inputScope {
        opened.surface.placed.view.overview.pointerMoved(to: CGPoint(x: 300, y: 100), inside: true)
      }
    }
    hover(opened)
    let start = try pixelShot(opened)
    XCTAssertNotEqual(start.rgb(bar.minX + 5, bar.midY), [0, 0, 0], "左端にいれば左端に出る")
    XCTAssertEqual(start.rgb(bar.maxX - 5, bar.midY), [0, 0, 0])
    opened.surface.scroll(toX: opened.surface.scrollState().limits.maximum.x)
    let end = try pixelShot(opened)
    XCTAssertEqual(end.rgb(bar.minX + 5, bar.midY), [0, 0, 0])
    XCTAssertNotEqual(end.rgb(bar.maxX - 5, bar.midY), [0, 0, 0], "右端まで送れば右端に出る")

    let narrow = try hosted(rows(10), wraps: false)
    hover(narrow)
    let shot = try pixelShot(narrow)
    for x in stride(from: bar.minX + 2, to: bar.maxX, by: 20) {
      XCTAssertEqual(shot.rgb(x, bar.midY), [0, 0, 0], "横に続かなければ無い（x \(x)）")
    }
  }
}
