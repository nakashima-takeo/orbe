import XCTest

@MainActor final class TouchTests: XCTestCase {
  private let app = XCUIApplication()

  private var allow: XCUIElement { app.buttons["今回のみ許可"] }

  private var longLine: XCUIElement {
    app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'DATABASE_URL'")).firstMatch
  }

  override func setUp() async throws {
    continueAfterFailure = false
  }

  func testLeftEdgeSwipeGoesBack() {
    openDiff()
    drag(from: 0, to: 0.25, holding: 0.5)
    XCTAssertTrue(allow.isHittable, "途中で指を止めて離すと、画面にとどまる")
    drag(from: 0, to: 0.95)
    XCTAssertTrue(allow.waitForNonExistence(timeout: 10), "左端からのスワイプで戻る")
  }

  func testDiffScrollsWithoutGoingBack() {
    openDiff()
    let start = longLine.frame.minX
    drag(from: 0.8, to: 0.2)
    XCTAssertLessThan(longLine.frame.minX, start - 10, "左へのスワイプで、差分の続きが出る")
    drag(from: 0.2, to: 0.95)
    XCTAssertEqual(longLine.frame.minX, start, accuracy: 1, "右へのスワイプで、差分の先頭に戻る")
    drag(from: 0.2, to: 0.95)
    XCTAssertTrue(allow.isHittable, "差分の先頭で右へスワイプしても、画面にとどまる")
  }

  func testInstructionStaysAboveKeyboard() {
    open("docs")
    write(in: "続けて指示を入力…", andPress: "送信")
  }

  func testNewConversationStaysAboveKeyboard() {
    open("new")
    write(in: "指示を入力…", andPress: "送信")
  }

  func testPlanRevisionStaysAboveKeyboard() {
    open("plan")
    app.buttons["修正を依頼"].tap()
    write(in: "修正内容を入力…", andPress: "送信")
  }

  func testFreeAnswerStaysAboveKeyboard() {
    open("gw")
    app.buttons.matching(NSPredicate(format: "label CONTAINS 'その他（自由入力）'")).firstMatch.tap()
    write(in: "回答", andPress: "次へ")
  }

  func testDeviceNameStaysAboveKeyboard() {
    open("confirm")
    write(in: "iPhone の名前", andPress: "登録")
  }

  private func open(_ screen: String) {
    app.launchArguments = ["--screen", screen]
    app.launch()
  }

  private func openDiff() {
    open("diff")
    XCTAssertTrue(allow.waitForExistence(timeout: 10))
  }

  private func drag(from start: CGFloat, to end: CGFloat, holding hold: TimeInterval = 0) {
    let height = longLine.frame.midY / app.frame.height
    app.coordinate(withNormalizedOffset: CGVector(dx: start, dy: height)).press(
      forDuration: 0.05,
      thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: end, dy: height)),
      withVelocity: .default, thenHoldForDuration: hold)
  }

  private func write(in label: String, andPress title: String) {
    let multiline = app.textViews[label]
    let field = multiline.waitForExistence(timeout: 5) ? multiline : app.textFields[label]
    let button = app.buttons[title]
    let keyboard = app.keyboards.firstMatch
    field.tap()
    field.typeText(String(repeating: "英語版の例も、同じ順番で足してください。", count: 6))
    XCTAssertTrue(keyboard.waitForExistence(timeout: 10))
    let picture = XCTAttachment(screenshot: app.screenshot())
    picture.lifetime = .keepAlways
    add(picture)
    XCTAssertTrue(field.isHittable)
    XCTAssertLessThanOrEqual(field.frame.maxY, button.frame.minY, "ボタンが入力欄に重ならない")
    XCTAssertLessThanOrEqual(button.frame.maxY, keyboard.frame.minY, "ボタンがキーボードに隠れない")
    button.tap()
    XCTAssertTrue(field.waitForNonExistence(timeout: 10), "キーボードが出たまま、ボタンを押せる")
  }
}
