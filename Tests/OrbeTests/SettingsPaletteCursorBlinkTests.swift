import XCTest

@testable import Orbe

@MainActor
extension SettingsPaletteTests {
  private var cursorBlinkRow: Int { rootRow(.cursorStyleBlink) }

  func testCursorBlinkToggleWithLeft() {
    let p = model(cursorStyleBlink: false)
    let applied = captureApply(p)
    p.render.onDown()
    p.render.onDown()
    p.render.onDown()
    p.render.onLeft()
    XCTAssertEqual(applied()?.cursorStyleBlink, true)
    XCTAssertTrue(p.render.rows[cursorBlinkRow].label.contains("オン"))
  }

  func testCursorBlinkToggleWithEnter() {
    let p = model(cursorStyleBlink: false)
    let applied = captureApply(p)
    p.render.onDown()
    p.render.onDown()
    p.render.onDown()
    p.render.onActivate()
    XCTAssertEqual(applied()?.cursorStyleBlink, true)
    XCTAssertTrue(p.render.rows[cursorBlinkRow].label.contains("オン"))
    XCTAssertNil(p.render.breadcrumb, "潜らない（root のまま）")
  }

  func testCursorBlinkTogglesBackToOff() {
    let p = model(cursorStyleBlink: true)
    let applied = captureApply(p)
    p.render.onDown()
    p.render.onDown()
    p.render.onDown()
    _ = p.render.onRight()
    XCTAssertEqual(applied()?.cursorStyleBlink, false)
    XCTAssertTrue(p.render.rows[cursorBlinkRow].label.contains("オフ"))
  }

}
