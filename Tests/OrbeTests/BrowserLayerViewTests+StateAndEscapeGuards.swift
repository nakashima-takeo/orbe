import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `BrowserLayerView` の非焦点ホバー非キー解除、ドラッグキャンセル閉鎖時の幅・サイドバー記憶保全、
/// および `Esc` 長押しリピートの非連鎖閉鎖と通常ページ素通しを守る。
extension BrowserLayerViewTests {
  private func keyEventWithRepeat(
    _ chars: String, keyCode: UInt16, isRepeat: Bool, in window: NSWindow
  ) -> NSEvent {
    NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [],
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
      context: nil, characters: chars, charactersIgnoringModifiers: chars,
      isARepeat: isRepeat, keyCode: keyCode)!
  }

  private func dragMouse(_ type: NSEvent.EventType, x: CGFloat, in hosted: Hosted) -> NSEvent {
    let point = hosted.browser.convert(NSPoint(x: x, y: 200), to: nil)
    return NSEvent.mouseEvent(
      with: type, location: point, modifierFlags: [], timestamp: 0,
      windowNumber: hosted.window.windowNumber, context: nil, eventNumber: 0,
      clickCount: 1, pressure: 1)!
  }

  /// 非焦点の右シートへホバーした状態でウィンドウが非キーになったとき、
  /// `isSheetHovered` と強調見た目（ツールバー強調・枠線・左落ち影）が確実に解除される。
  func testUnfocusedSheetHoverAppearanceClearsOnWindowDidResignKey() {
    let hosted = hostBrowser()
    let (window, browser) = (hosted.window, hosted.browser)
    browser.setMode(.sheet, animated: false)
    window.makeFirstResponder(nil)
    browser.setFocused(false)
    XCTAssertFalse(browser.isBrowserFocused, "前提: 右シートは非焦点")
    XCTAssertFalse(browser.toolbar.isInteractiveFocused, "前提: 非焦点・非ホバーでは非強調")
    let softOpacity = browser.sheetView.layer?.shadowOpacity ?? -1

    let enter = NSEvent.enterExitEvent(
      with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
      windowNumber: window.windowNumber, context: nil, eventNumber: 0,
      trackingNumber: 0, userData: nil)!
    browser.sheetView.mouseEntered(with: enter)
    XCTAssertTrue(browser.isSheetHovered, "前提: 非焦点右シートをホバー中")
    XCTAssertTrue(browser.toolbar.isInteractiveFocused, "前提: ホバーでツールバーが強調される")
    let hoveredOpacity = browser.sheetView.layer?.shadowOpacity ?? -1
    XCTAssertGreaterThan(hoveredOpacity, softOpacity, "前提: ホバーで影が濃くなる")

    browser.windowDidResignKey()
    XCTAssertFalse(browser.isSheetHovered, "非キー化でホバー状態を解除する")
    XCTAssertFalse(browser.toolbar.isInteractiveFocused, "非焦点ホバー中の非キー化でツールバー強調を解除する")
    XCTAssertEqual(
      browser.sheetView.layer?.shadowOpacity ?? -1, softOpacity, accuracy: 0.001,
      "非焦点ホバー中の非キー化で影の強調を解除する")
  }

  /// リサイズドラッグ中にマウスを離さず閉鎖したとき、ドラッグキャンセルによる復元後幅を基準に
  /// 閉鎖フェード幅とサイドバー開閉記憶（横並び保持／狭幅リセット）が決まる。
  func testClosingDuringResizeDragCancelsBeforeComputingClosingWidthAndSidebarMemory() {
    let hosted = hostBrowser(reduceMotion: false)
    let browser = hosted.browser
    let handle = browser.resizeHandle

    // 1. 横並びサイドバー開（600pt）から仮幅 380pt（狭幅）へドラッグ中に閉鎖 → 600pt 復元・開記憶保持。
    browser.setSheetRatio(0.60)
    browser.setMode(.sheet, animated: false)
    hosted.stage.layoutSubtreeIfNeeded()
    browser.setSidebarOpen(true)
    XCTAssertTrue(browser.isSidebarOpen && !browser.isSidebarOverlay, "前提: 横並びサイドバー開")

    handle.mouseDown(
      with: dragMouse(.leftMouseDown, x: browser.sheetView.frame.minX + 4, in: hosted))
    handle.mouseDragged(with: dragMouse(.leftMouseDragged, x: 620, in: hosted))
    XCTAssertEqual(browser.sheetView.frame.width, 380, accuracy: 0.5, "前提: 仮幅 380pt")
    XCTAssertTrue(browser.isSidebarOverlay, "前提: 仮幅で一時的に狭幅オーバーレイ化")

    browser.setMode(.closed, animated: true)
    XCTAssertTrue(browser.isFading)
    XCTAssertEqual(
      browser.sheetView.frame.width, 600, accuracy: 0.5,
      "ドラッグキャンセル後の確定幅 600pt で閉鎖フェードする")
    pumpMain(until: { !browser.isFading }, timeout: 2, "横並び閉鎖フェード完了")

    browser.setMode(.sheet, animated: false)
    XCTAssertTrue(browser.isSidebarOpen, "ドラッグキャンセル閉鎖で横並びサイドバー開記憶を保つ")
    XCTAssertFalse(browser.isSidebarOverlay)
    XCTAssertEqual(browser.sheetRatio, 0.60, accuracy: 0.001)

    // 2. 狭幅オーバーレイ開（400pt）から仮幅 600pt（横並び）へドラッグ中に閉鎖 → 400pt 復元・狭幅記憶リセット。
    browser.setSheetRatio(0.40)
    hosted.stage.layoutSubtreeIfNeeded()
    browser.setSidebarOpen(true)
    XCTAssertTrue(browser.isSidebarOverlay, "前提: 狭幅オーバーレイ開")

    handle.mouseDown(
      with: dragMouse(.leftMouseDown, x: browser.sheetView.frame.minX + 4, in: hosted))
    handle.mouseDragged(with: dragMouse(.leftMouseDragged, x: 400, in: hosted))
    XCTAssertEqual(browser.sheetView.frame.width, 600, accuracy: 0.5, "前提: 仮幅 600pt")
    XCTAssertFalse(browser.isSidebarOverlay, "前提: 仮幅で一時的に横並び化")

    browser.setMode(.closed, animated: true)
    XCTAssertEqual(
      browser.sheetView.frame.width, 400, accuracy: 0.5,
      "ドラッグキャンセル後の確定幅 400pt で閉鎖フェードする")
    pumpMain(until: { !browser.isFading }, timeout: 2, "狭幅閉鎖フェード完了")

    browser.setMode(.sheet, animated: false)
    XCTAssertFalse(browser.isSidebarOpen, "狭幅オーバーレイ開からのドラッグキャンセル閉鎖では記憶をリセットする")
  }

  /// 上位オーバーレイ（ポップオーバー・狭幅オーバーレイ・案内カード）を閉じた直後の `Esc` キーリピートは
  /// 消費しつつ背後のページ内検索バー等へ連鎖閉鎖せず、閉じる対象がない通常ページでは `Esc` を素通しする。
  func testEscapeRepeatDoesNotChainCloseUnderlyingFindBarWhileNormalPagePassesThrough() throws {
    let server = try LocalLoopbackHTTPServer(routes: [
      "/page": "<!doctype html><title>P</title><p>hello</p>"
    ])
    defer { server.stop() }
    let hosted = hostBrowser()
    let (window, browser) = (hosted.window, hosted.browser)
    browser.setSheetRatio(0.40)
    browser.setMode(.sheet, animated: false)
    var finishes = 0
    browser.onNavigationFinish = { finishes += 1 }
    browser.load(server.url(for: "/page"))
    pumpMain(until: { finishes >= 1 }, timeout: 5, "初期ページ読込完了")
    browser.focusBrowser()

    let esc = keyEventWithRepeat("\u{1B}", keyCode: 53, isRepeat: false, in: window)
    let escRepeat = keyEventWithRepeat("\u{1B}", keyCode: 53, isRepeat: true, in: window)

    // 1. 通常ページ（閉じる対象なし）: 単打・リピートとも performKeyEquivalent で素通し（false）。
    XCTAssertFalse(browser.performKeyEquivalent(with: esc), "通常ページでは Esc を素通しする")
    XCTAssertFalse(browser.performKeyEquivalent(with: escRepeat), "通常ページでは Esc リピートも素通しする")

    // 2. Find バー＋ポップオーバー重畳: 単打でポップオーバーのみ閉じ、続くリピートは Find バーを閉じない。
    browser.openFindBar()
    browser.openPopover(.profile)
    XCTAssertTrue(browser.findController.isOpen && browser.isPopoverOpen)
    XCTAssertTrue(browser.performKeyEquivalent(with: esc))
    XCTAssertFalse(browser.isPopoverOpen, "単打 Esc でポップオーバーが閉じる")
    XCTAssertTrue(browser.findController.isOpen, "背後の Find バーは残る")
    XCTAssertTrue(browser.performKeyEquivalent(with: escRepeat), "Find バー開中の Esc リピートは消費する")
    XCTAssertTrue(browser.findController.isOpen, "Esc リピートで Find バーまで連鎖閉鎖しない")
    browser.keyDown(with: escRepeat)
    XCTAssertTrue(browser.findController.isOpen, "keyDown の Esc リピートでも Find バーを閉じない")
    XCTAssertTrue(browser.performKeyEquivalent(with: esc))
    XCTAssertFalse(browser.findController.isOpen, "次の単打 Esc で Find バーが閉じる")

    // 3. Find バー＋狭幅オーバーレイ重畳: 単打でオーバーレイのみ閉じ、リピートは背後 Find バーを保護。
    browser.openFindBar()
    browser.toggleSidebar()
    XCTAssertTrue(browser.isSidebarOverlay && browser.findController.isOpen)
    XCTAssertTrue(browser.performKeyEquivalent(with: esc))
    XCTAssertFalse(browser.isSidebarOpen)
    XCTAssertTrue(browser.findController.isOpen)
    XCTAssertTrue(browser.performKeyEquivalent(with: escRepeat))
    XCTAssertTrue(browser.findController.isOpen)
    XCTAssertTrue(browser.performKeyEquivalent(with: esc))
    XCTAssertFalse(browser.findController.isOpen)
  }
}
