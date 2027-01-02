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

  func testRepeatedTapOnQueueDoesNotCancelAnother() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = ["--screen", "queuedMore"]
    app.launch()
    let open = app.buttons["ほか 2 件"]
    let close = app.buttons["閉じる"]
    let remaining = app.staticTexts["予約 2"]
    XCTAssertTrue(open.waitForExistence(timeout: 10))
    let place = app.coordinate(withNormalizedOffset: .zero)
      .withOffset(CGVector(dx: open.frame.midX, dy: open.frame.midY))
    place.doubleTap()
    XCTAssertTrue(close.waitForExistence(timeout: 10), "「ほか 2 件」を押すと、一覧が開く")
    XCTAssertFalse(remaining.waitForExistence(timeout: 1), "続けて押しても、同じ場所に来た予約は取り消さない")
    place.doubleTap()
    XCTAssertTrue(remaining.waitForExistence(timeout: 10), "間を空けて同じ場所を押すと、最後の予約を取り消す")
    XCTAssertFalse(remaining.waitForNonExistence(timeout: 1), "続けて押しても、同じ場所に来た次の予約は取り消さない")
    place.tap()
    XCTAssertTrue(remaining.waitForNonExistence(timeout: 10), "間を空けて同じ場所を押すと、次の予約を取り消す")
  }
}
