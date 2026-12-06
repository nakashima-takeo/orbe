import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 循環のキー——Tab・⇧Tab は、字を打つ場の外では画面を Changes → PR → Files の順（⇧Tab は逆順）に切り替え、字を打つ場では
/// フォーカスの受け手への入力になる。⌃Tab・⌃⇧Tab は字を打つ場からでも切り替える。循環の途中（循環のキーで画面を切り替えた直後）は、
/// 着いた先が本文でも Tab で切り替え続け、ほかのキー・マウスの押下・窓を離れること（ほかのアプリや窓へ移ること）で解ける。
/// 面の中の確認が出ている間と、変換中は切り替えない。切り替えた後に押し続けて届くキーリピートは捨てる。キーと押下はアプリの
/// 配送の口（`NSApp.sendEvent`）から送り、面のイベントモニターを通す。窓を OS の表示の並びに入れていない（`placeOffscreen`
/// していない）ので、素通しされたキーは受け手に届かない。確かめるのは画面が替わるかどうかだけ。
///
/// 壊れると何が起きるか: 一覧から Tab で画面を回せない。入力欄や本文で Tab を押すと画面が切り替わり、字下げできない。Tab を
/// 続けて押すと、着いた Files の本文が字下げされて未保存になる。一度 Tab で回すと、その後ずっと本文の Tab が字下げにならない。
/// 確認を出している間の ⌃Tab で、確認がキャンセルとして閉じて画面が替わる。変換中の Tab で画面が切り替わって変換が壊れる。
/// 押し続けると画面が次々に送られる。
extension PullRequestPaneTests {
  private var tab: String { "\t" }
  private var backTab: String { "\u{19}" }

  /// 一覧にフォーカスがあれば、Tab で順に、⇧Tab で逆順に回り、端からは反対の端へ回る。押し続けて届くキーリピートでは進まない。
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

  /// 字を打つ場（編集できる本文・絞り込みの欄）では、Tab はフォーカスの受け手への入力になり、⌃Tab で画面が切り替わる。フォーカスが面の外にあれば、
  /// ⌃Tab でも切り替えない。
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

    // 上のバーで PR の画面へ移り、絞り込みの欄を押して入る（押下が循環の途中を解く）。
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

  /// 循環の途中は、Tab で着いた Files の本文でも、続く Tab で画面を切り替える。ほかのキーか押下を挟むか、窓を離れれば、本文の
  /// Tab は字下げに戻る。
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
    // 窓を離れたこと（窓が key でなくなったこと）を、OS の代わりに知らせる。
    NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: hosted.window)
    press(tab, in: hosted)
    XCTAssertEqual(screen(hosted), .files, "窓を離れれば、戻った本文の Tab は字下げに戻る")
  }

  /// 面の中の確認が出ている間は、⌃Tab でも画面を替えず、確認も出たまま残る。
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

  /// フォーカスの受け手が変換中（未確定の字がある）なら、循環の途中の Tab も、⌃Tab も素通しする（キーは日本語入力へ）。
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

  /// 根 `root` に置いたファイルを Files の画面で開く（フォーカスは本文に入る）。
  private func openedFile(_ root: String, _ hosted: Hosted) throws -> EditorDocument {
    let url = URL(fileURLWithPath: root).appendingPathComponent("c.swift")
    try Data("let c = 1\n".utf8).write(to: url)
    hosted.pane.open(url, as: .pinned)
    return try XCTUnwrap(hosted.pane.document)
  }

  /// マウスの押下を、窓座標の点 `location` へアプリの配送の口から送る。窓を並べていないので、押下はどのビューにも届かず
  /// （追跡ループに入らず、配送はすぐ戻る）、イベントモニターだけが見る。
  private func pressMouse(at location: NSPoint, in hosted: Hosted) {
    NSApp.sendEvent(.mouse(.leftMouseDown, at: location, in: hosted.window))
  }

  /// キー `chars` を、アプリの配送の口から窓へ送る。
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
