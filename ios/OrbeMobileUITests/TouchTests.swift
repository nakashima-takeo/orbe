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

  func testLeftEdgeSwipeGoesBackFromScreenShownAtLaunch() {
    openDiff()
    drag(from: 0, to: 0.95)
    XCTAssertFalse(
      allow.exists,
      "左端からのスワイプで戻る。待たずに成り立たなければ、testDiffScrollsWithoutGoingBack の「画面にとどまる」の確認も早すぎる")
  }

  func testRepeatedTapDoesNotAnswerNextRequest() {
    openDiff()
    app.buttons["戻る"].tap()
    row("bin/rails db:migrate").tap()
    XCTAssertTrue(allow.waitForExistence(timeout: 10))
    let place = app.coordinate(withNormalizedOffset: .zero)
      .withOffset(CGVector(dx: allow.frame.midX, dy: allow.frame.midY))
    place.doubleTap()
    XCTAssertTrue(longLine.waitForExistence(timeout: 10), "答えると、次の問い合わせに替わる")
    XCTAssertFalse(longLine.waitForNonExistence(timeout: 1), "続けて押しても、次の問い合わせには答えない")
    place.tap()
    XCTAssertTrue(longLine.waitForNonExistence(timeout: 10), "間を空けて同じ場所を押すと、次の問い合わせに答える")
  }

  func testLeftEdgeSwipeGoesBackToList() {
    open("list")
    let row = row("bin/rails db:migrate")
    XCTAssertTrue(row.waitForExistence(timeout: 10))
    row.tap()
    XCTAssertTrue(allow.waitForExistence(timeout: 10))
    drag(from: 0, to: 0.95)
    XCTAssertTrue(allow.waitForNonExistence(timeout: 10), "左端からのスワイプで戻る")
    let height = app.staticTexts["Orbe"].frame.midY / app.frame.height
    drag(from: 0, to: 0.95, at: height)
    row.tap()
    XCTAssertTrue(allow.waitForExistence(timeout: 10), "一覧で左端からスワイプしても、続けて操作できる")
  }

  func testDiffScrollsWithoutGoingBack() {
    openDiff()
    let start = longLine.frame.minX
    let height = longLine.frame.midY / app.frame.height
    drag(from: 0.6, to: 0.2, at: height)
    XCTAssertLessThan(longLine.frame.minX, start - 100, "左へのスワイプで、差分の続きが出る")
    // 左へは勢いで右端まで流れることがあり、右への 1 回では先頭に届かない。
    drag(from: 0.2, to: 0.95, at: height)
    drag(from: 0.2, to: 0.95, at: height)
    XCTAssertEqual(longLine.frame.minX, start, accuracy: 1, "右へのスワイプで、差分の先頭に戻る")
    drag(from: 0.2, to: 0.95, at: height)
    XCTAssertTrue(allow.isHittable, "差分の先頭で右へスワイプしても、画面にとどまる")
  }

  func testInterruptStaysInConversation() {
    open("list")
    let row = row("deploy スクリプトの整理")
    XCTAssertTrue(row.waitForExistence(timeout: 10))
    row.tap()
    let interrupt = app.buttons["中断"]
    XCTAssertTrue(interrupt.waitForExistence(timeout: 10))
    interrupt.tap()
    keepPicture()
    XCTAssertTrue(
      app.textFields["続けて指示を入力…"].waitForExistence(timeout: 10), "中断すると、次の指示の入力欄が出る")
    app.buttons["戻る"].tap()
    XCTAssertTrue(app.staticTexts["Orbe"].waitForExistence(timeout: 10), "戻ると、開いた元の一覧に戻る")
  }

  func testInstructionStaysAboveKeyboard() {
    open("queuedStop")
    write(in: "続けて指示を入力…", andPress: "送信")
    checkConversationIsOpen()
    let sent = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '英語版の例も'")).firstMatch
    let field = app.textFields["次の指示を予約入力…"]
    XCTAssertTrue(sent.waitForExistence(timeout: 10))
    XCTAssertTrue(field.waitForExistence(timeout: 10))
    XCTAssertLessThanOrEqual(
      sent.frame.maxY, field.frame.minY, "前の応答が画面より長くても、送った指示の全体が、入力欄の上に見える")
  }

  func testNewConversationStaysAboveKeyboard() {
    open("new")
    write(in: "指示を入力…", andPress: "送信")
    checkConversationIsOpen()
    app.buttons["戻る"].tap()
    XCTAssertTrue(app.buttons["ワークスペース"].waitForExistence(timeout: 10), "戻ると、ワークスペースに戻る")
  }

  private func checkConversationIsOpen() {
    XCTAssertTrue(app.buttons["戻る"].exists, "送った後も、その会話に残る")
    XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 10), "送ると、キーボードが閉じる")
    keepPicture()
  }

  func testPlanRevisionStaysAboveKeyboard() {
    open("plan")
    app.buttons["修正を依頼"].tap()
    write(in: "修正内容を入力…", andPress: "送信")
  }

  func testReopenedPlanOffersChoices() {
    open("plan")
    app.buttons["修正を依頼"].tap()
    XCTAssertTrue(app.textFields["修正内容を入力…"].waitForExistence(timeout: 10))
    app.buttons["戻る"].tap()
    row("自動再接続").tap()
    XCTAssertTrue(
      app.buttons["承認（編集ごとに確認）"].waitForExistence(timeout: 10), "開き直すと、ほかの答えを選べる")
  }

  func testNewConversationShowsNotice() {
    open("notice")
    let notice = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '登録を解除しました'"))
      .firstMatch
    XCTAssertTrue(notice.waitForExistence(timeout: 10), "ほかの画面で行った操作の結果を知らせる")
  }

  func testFailedAnswerKeepsButtonName() {
    open("fail")
    let failure = app.staticTexts.matching(
      NSPredicate(format: "label CONTAINS '届いたかを確認できません'")
    ).firstMatch
    XCTAssertTrue(failure.waitForExistence(timeout: 10))
    XCTAssertTrue(app.buttons["回答を送信"].exists, "失敗した後も、押すと何を送るかを名前で示す")
  }

  func testFreeAnswerStaysAboveKeyboard() {
    open("gw")
    let options = ["legacy は残す", "legacy も削除する", "何も削除しない", "その他（自由入力）"].map(row)
    XCTAssertTrue(options[3].waitForExistence(timeout: 10))
    let places = options.map(\.frame)
    options[1].tap()
    XCTAssertEqual(options.map(\.frame), places, "選んでも、選択肢の文字は動かない")
    options[3].tap()
    XCTAssertLessThanOrEqual(
      app.textFields["回答"].frame.maxY, app.buttons["次へ"].frame.minY, "選ぶと、入力欄の全体が見える")
    let scrolled = options.map(\.frame)
    options[2].tap()
    XCTAssertEqual(options.map(\.frame), scrolled, "「その他」から選び直しても、画面は動かない")
    options[3].tap()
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

  private func row(_ text: String) -> XCUIElement {
    app.buttons.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
  }

  private func openDiff() {
    open("diff")
    XCTAssertTrue(allow.waitForExistence(timeout: 10))
  }

  private func drag(from start: CGFloat, to end: CGFloat, at height: CGFloat = 0.5) {
    app.coordinate(withNormalizedOffset: CGVector(dx: start, dy: height)).press(
      forDuration: 0.05,
      thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: end, dy: height)))
  }

  private func keepPicture() {
    let picture = XCTAttachment(screenshot: app.screenshot())
    picture.lifetime = .keepAlways
    add(picture)
  }

  private func write(in label: String, andPress title: String) {
    let field = app.textFields[label]
    let button = app.buttons[title]
    let keyboard = app.keyboards.firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 10))
    field.tap()
    field.typeText(String(repeating: "英語版の例も、同じ順番で足してください。", count: 6))
    XCTAssertTrue(keyboard.waitForExistence(timeout: 10))
    keepPicture()
    XCTAssertTrue(field.isHittable)
    XCTAssertLessThanOrEqual(field.frame.maxY, button.frame.minY, "ボタンが入力欄に重ならない")
    XCTAssertLessThanOrEqual(
      button.frame.maxY + 7, keyboard.frame.minY, "ボタンとキーボードの間が空き、キーボードに隠れない")
    button.tap()
    XCTAssertTrue(field.waitForNonExistence(timeout: 10), "キーボードが出たまま、ボタンを押せる")
  }
}
