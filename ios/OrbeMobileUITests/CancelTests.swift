import XCTest

@MainActor final class CancelTests: XCTestCase {
  func testRepeatedTapOnCancelDoesNotDeleteConversation() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["--screen", "creating"]
    app.launch()
    let cancel = app.buttons["中断"]
    let delete = app.buttons["削除"]
    XCTAssertTrue(cancel.waitForExistence(timeout: 10))
    let place = app.coordinate(withNormalizedOffset: .zero)
      .withOffset(CGVector(dx: cancel.frame.midX, dy: cancel.frame.minY + 8))
    place.doubleTap()
    XCTAssertTrue(delete.waitForExistence(timeout: 10), "中断すると、同じ画面で、失敗に替わる")
    XCTAssertFalse(delete.waitForNonExistence(timeout: 1), "続けて押しても、替わって出た「削除」は押されない")
    place.tap()
    XCTAssertTrue(delete.waitForNonExistence(timeout: 10), "間を空けて同じ場所を押すと、削除する")
  }
}
