import XCTest

@testable import Orbe

final class SurfaceKeyboardTests: OrbeTestCase {
  func testOnlyNonControlTextCarriesToTheKey() {
    XCTAssertTrue(SurfaceKeyInput.textCarriesToKey(" "))
    XCTAssertFalse(SurfaceKeyInput.textCarriesToKey("\u{1f}"))
    XCTAssertTrue(SurfaceKeyInput.textCarriesToKey("~"))
    XCTAssertFalse(SurfaceKeyInput.textCarriesToKey("\u{7f}"))
    XCTAssertFalse(SurfaceKeyInput.textCarriesToKey("\r"), "Enter")
    XCTAssertTrue(SurfaceKeyInput.textCarriesToKey("あ"))
    XCTAssertTrue(SurfaceKeyInput.textCarriesToKey("🎉"))
  }
}
