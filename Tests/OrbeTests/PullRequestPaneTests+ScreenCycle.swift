import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

extension PullRequestPaneTests {
  private var tab: String { "\t" }
  private var backTab: String { "\u{19}" }

  func testTabCyclesTheScreensFromTheListAndShiftTabReverses() throws {
    let hosted = host(try registeredRoot())
    shownWithRows(hosted)
    pumpMain(until: { hosted.window.firstResponder === hosted.list }, "前提: 一覧にフォーカス")

    press(tab, in: hosted)
    XCTAssertEqual(screen(hosted), .files, "PR の次は Files")
    press(tab, isRepeat: true, in: hosted)
    XCTAssertEqual(screen(hosted), .files, "押し続けて届くキーリピートでは進まない")
    press(tab, in: hosted)
    XCTAssertEqual(screen(hosted), .changes, "Files の次は端を回って Changes")
    press(backTab, .shift, in: hosted)
    XCTAssertEqual(screen(hosted), .files, "⇧Tab は逆順で、Changes の前は端を回って Files")
    press(backTab, .shift, isRepeat: true, in: hosted)
    XCTAssertEqual(screen(hosted), .files, "⇧Tab のキーリピートでも進まない")
  }

  func testTypingPlacesKeepTabAndControlTabStillCycles() throws {
    let root = try registeredRoot()
    let hosted = host(root)
    let document = try openedFile(root, hosted)
    XCTAssertTrue(hosted.window.firstResponder === document.surface.placeView, "前提: 本文にフォーカス")

    press(tab, in: hosted)
    XCTAssertEqual(screen(hosted), .files, "本文の Tab は字下げで、画面は替わらない")
    press(backTab, .shift, in: hosted)
    XCTAssertEqual(screen(hosted), .files, "本文の ⇧Tab は字下げ戻しで、画面は替わらない")
    press(tab, .control, in: hosted)
    XCTAssertEqual(screen(hosted), .changes, "⌃Tab は本文からでも切り替える")

    hosted.pane.switchScreen(.pullRequest)
    let field = try filterField(hosted)
    pressMouse(at: field.centerInWindow, in: hosted)
    XCTAssertTrue(hosted.window.makeFirstResponder(field))
    press(tab, in: hosted)
    XCTAssertEqual(screen(hosted), .pullRequest, "入力欄の Tab は欄へ")
    press(backTab, [.control, .shift], in: hosted)
    XCTAssertEqual(screen(hosted), .changes, "⌃⇧Tab は入力欄からでも、逆順に切り替える")

    let outsider = NSTextField(frame: NSRect(x: 0, y: 0, width: 80, height: 20))
    hosted.window.contentView?.superview?.addSubview(outsider)
    XCTAssertTrue(hosted.window.makeFirstResponder(outsider))
    press(tab, .control, in: hosted)
    XCTAssertEqual(screen(hosted), .changes, "フォーカスが面の外なら、⌃Tab でも切り替えない")
  }

  func testCyclingContinuesThroughTheBodyUntilAnotherKeyPressOrLeavingTheWindow() throws {
    let root = try registeredRoot()
    let hosted = host(root)
    let document = try openedFile(root, hosted)
    shownWithRows(hosted)
    pumpMain(until: { hosted.window.firstResponder === hosted.list }, "前提: 一覧にフォーカス")
    func bodyFocused(_ message: String) {
      pumpMain(until: { hosted.window.firstResponder === document.surface.placeView }, message)
    }

    press(tab, in: hosted)
    XCTAssertEqual(screen(hosted), .files)
    bodyFocused("前提: 着いた本文にフォーカス")
    press(tab, in: hosted)
    XCTAssertEqual(screen(hosted), .changes, "循環の途中は、着いた本文でも Tab で切り替える")

    press(tab, in: hosted)
    press(tab, in: hosted)
    XCTAssertEqual(screen(hosted), .files, "前提: Changes・PR を経て Files へ戻る")
    bodyFocused("前提: 着いた本文にフォーカス")
    press("\u{F703}", in: hosted)
    press(tab, in: hosted)
    XCTAssertEqual(screen(hosted), .files, "ほかのキーを挟めば、本文の Tab は字下げに戻る")

    press(backTab, [.control, .shift], in: hosted)
    press(tab, .control, in: hosted)
    XCTAssertEqual(screen(hosted), .files, "前提: PR を経て Files へ戻る")
    bodyFocused("前提: 着いた本文にフォーカス")
    pressMouse(at: document.surface.placeView.centerInWindow, in: hosted)
    press(tab, in: hosted)
    XCTAssertEqual(screen(hosted), .files, "本文を押せば、本文の Tab は字下げに戻る")

    press(backTab, [.control, .shift], in: hosted)
    press(tab, .control, in: hosted)
    XCTAssertEqual(screen(hosted), .files, "前提: PR を経て Files へ戻る")
    bodyFocused("前提: 着いた本文にフォーカス")
    NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: hosted.window)
    press(tab, in: hosted)
    XCTAssertEqual(screen(hosted), .files, "窓を離れれば、戻った本文の Tab は字下げに戻る")
  }

  func testConfirmKeepsTheScreenAndStaysShown() throws {
    let hosted = host(try registeredRoot())
    hosted.pane.confirm.show(
      EditorConfirmContent(
        title: "a.txt の変更を破棄しますか？", message: "この操作は元に戻せません。", confirmTitle: "破棄",
        label: "変更を破棄")
    ) {}
    XCTAssertTrue(hosted.pane.focusIsInConfirm, "前提: 確認がフォーカスを持つ")

    press(tab, .control, in: hosted)
    XCTAssertEqual(screen(hosted), .files, "確認が出ている間は画面が替わらない")
    XCTAssertTrue(hosted.pane.confirm.isShown, "確認は閉じない")
  }

  func testCompositionKeepsEveryCycleKey() throws {
    let root = try registeredRoot()
    let hosted = host(root)
    let document = try openedFile(root, hosted)
    press(backTab, [.control, .shift], in: hosted)
    press(tab, .control, in: hosted)
    XCTAssertEqual(screen(hosted), .files, "前提: PR を経て Files へ戻る（循環の途中）")
    pumpMain(
      until: { hosted.window.firstResponder === document.surface.placeView }, "前提: 本文にフォーカス")
    let client = try XCTUnwrap(document.surface.placeView as? NSTextInputClient)
    client.setMarkedText(
      "か", selectedRange: NSRange(location: 1, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    XCTAssertTrue(client.hasMarkedText(), "前提: 変換中")

    press(tab, in: hosted)
    XCTAssertEqual(screen(hosted), .files, "循環の途中でも、変換中の Tab は日本語入力へ")
    press(tab, .control, in: hosted)
    XCTAssertEqual(screen(hosted), .files, "変換中の ⌃Tab も日本語入力へ")
    client.unmarkText()
  }

  private func screen(_ hosted: Hosted) -> EditorScreen? { hosted.pane.group?.editor.screen }

  private func openedFile(_ root: String, _ hosted: Hosted) throws -> EditorDocument {
    let url = URL(fileURLWithPath: root).appendingPathComponent("c.swift")
    try Data("let c = 1\n".utf8).write(to: url)
    hosted.pane.open(url, as: .pinned)
    return try XCTUnwrap(hosted.pane.document)
  }

  private func pressMouse(at location: NSPoint, in hosted: Hosted) {
    NSApp.sendEvent(.mouse(.leftMouseDown, at: location, in: hosted.window))
  }

  private func press(
    _ chars: String, _ flags: NSEvent.ModifierFlags = [], isRepeat: Bool = false,
    in hosted: Hosted
  ) {
    NSApp.sendEvent(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: flags,
        timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: hosted.window.windowNumber, context: nil, characters: chars,
        charactersIgnoringModifiers: chars, isARepeat: isRepeat, keyCode: 0)!)
  }
}
