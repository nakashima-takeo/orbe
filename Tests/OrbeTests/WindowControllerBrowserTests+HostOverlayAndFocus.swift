import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 前面ホストオーバーレイ出現時のブラウザ一時状態解除（`prepareForHostOverlay`）と表示中遮断、
/// `setFocused(false)` の他アプリ往復（URL 編集保持）対下層移動（同期終了）、`windowDidBecomeKey()` の
/// `WKWebView` 焦点昇格とガード、およびローカル／自由スペース間の workspace 切替時ポップオーバー閉鎖を守る。
extension WindowControllerBrowserTests {
  /// 前面ホストオーバーレイ出現時にポップオーバー・URL 編集・リサイズドラッグ・JS ダイアログが一括解除され、
  /// 表示中はキー裁定・焦点取得・コマンド転送が遮断される。また他アプリ往復では URL 編集を維持し、
  /// 下層移動では field editor 確立前でも同期で URL 編集を終了する。
  @MainActor
  func testHostOverlayPreparesBrowserBlocksRoutingAndPreservesURLEditingAcrossAppSwitch() throws {
    let server = try LocalLoopbackHTTPServer(routes: [
      "/page": "<!doctype html><title>Page</title><p>hello</p>"
    ])
    defer { server.stop() }
    let window = OrbeWindowFake()
    let wc = try restore(
      [WorkspaceState(name: "main", rootPath: "/tmp", activeTab: 0, tabs: [Self.plain])],
      window: window)
    window.isKey = true
    let tab = try XCTUnwrap(wc.activeTab)
    wc.setBrowserMode(.sheet, animated: false)
    var finishes = 0
    wc.browserView.onNavigationFinish = { finishes += 1 }
    wc.browserView.load(server.url(for: "/page"))
    pumpMain(until: { finishes >= 1 }, timeout: 5, "ページ読込完了")

    assertPrepareForHostOverlayAndBlocking(wc: wc, window: window)
    try assertSetFocusedAcrossAppSwitchAndUnderlayMove(wc: wc, tab: tab, window: window)
  }

  @MainActor
  private func assertPrepareForHostOverlayAndBlocking(
    wc: WindowController, window: OrbeWindowFake
  ) {
    let browser = wc.browserView

    // 1. ホストオーバーレイ出現でポップオーバーが閉じる。
    browser.focusBrowser()
    browser.openPopover(.profile)
    XCTAssertTrue(browser.isPopoverOpen)
    wc.showHelp()
    XCTAssertFalse(browser.isPopoverOpen, "前面オーバーレイ出現でポップオーバーを閉じる")
    wc.dismissHelp()

    // 2. URL 編集中＋リサイズドラッグ中＋JS ダイアログ待機中から前面オーバーレイ出現で一括解除。
    browser.focusBrowser()
    browser.beginURLEditing()
    XCTAssertTrue(browser.isEditingURL)
    let handle = browser.resizeHandle
    let handlePt = handle.convert(NSPoint(x: 4, y: 200), to: nil)
    NSCursor.arrow.set()
    handle.mouseDown(with: .mouse(.leftMouseDown, at: handlePt, in: window))
    XCTAssertTrue(NSCursor.current === NSCursor.resizeLeftRight, "前提: リサイズドラッグ中")
    wc.showHelp()
    XCTAssertFalse(browser.isEditingURL, "前面オーバーレイ出現で URL 編集を外因終了する")
    XCTAssertTrue(NSCursor.current === NSCursor.arrow, "前面オーバーレイ出現でドラッグを中断しカーソル復帰")

    // 3. 前面オーバーレイ表示中: ownsKeyRouting / focusBrowser / beginURLEditing / openFindBar /
    //    keyDown / cancelOperation / onWindowCommand がすべて遮断される。
    window.makeFirstResponder(nil)
    XCTAssertFalse(browser.ownsKeyRouting)
    let tabsBefore = wc.browserSession.store.tabs.count
    browser.focusBrowser()
    XCTAssertFalse(browser.focusIsInside, "前面オーバーレイ表示中は focusBrowser() で焦点を奪わない")
    browser.beginURLEditing()
    XCTAssertFalse(browser.isEditingURL, "前面オーバーレイ表示中は beginURLEditing() を抑止する")
    browser.openFindBar()
    XCTAssertFalse(browser.findController.isOpen, "前面オーバーレイ表示中は openFindBar() を抑止する")
    browser.keyDown(with: keyEvent("\u{1B}", keyCode: 53, in: window))
    browser.cancelOperation(nil)
    browser.onWindowCommand?(.toggleBrowser)
    XCTAssertEqual(wc.browserMode, .sheet, "前面オーバーレイ表示中は onWindowCommand を遮断する")
    XCTAssertEqual(wc.browserSession.store.tabs.count, tabsBefore)
    XCTAssertEqual(wc.presentedOverlay, .help)
    wc.dismissHelp()
  }

  @MainActor
  private func assertSetFocusedAcrossAppSwitchAndUnderlayMove(
    wc: WindowController, tab: TerminalTab, window: OrbeWindowFake
  ) throws {
    let browser = wc.browserView
    browser.focusBrowser()
    browser.beginURLEditing()
    let editor = try waitEditor(in: browser.barHost, window: window, "URL 欄 field editor 確立")
    editor.string = "https://keep-on-resign.example"

    // 1. 他アプリ往復（window.isKey = false → true）: 焦点はブラウザ内に残るため URL 編集・下書きを維持。
    window.isKey = false
    XCTAssertTrue(browser.isEditingURL, "他アプリ切替（windowDidResignKey）で URL 編集を消さない")
    XCTAssertEqual(editor.string, "https://keep-on-resign.example")
    window.isKey = true
    XCTAssertTrue(browser.isEditingURL, "復帰後も URL 編集と入力下書きを維持する")
    XCTAssertTrue(window.firstResponder === editor)
    browser.cancelURLEditing()

    // 2. 下層移動（field editor 確立前の beginURLEditing 直後）: focusIsInside == false で同期終了。
    browser.focusBrowser()
    browser.beginURLEditing()
    XCTAssertTrue(browser.isEditingURL, "前提: URL 編集開始直後（field editor 未確立）")
    XCTAssertTrue(window.makeFirstResponder(tab.surface))
    XCTAssertFalse(browser.focusIsInside)
    XCTAssertFalse(browser.isEditingURL, "下層移動時は field editor 確立前でも同期で URL 編集を終了する")
  }

  /// 非キー化でポップオーバーが閉じた後の `windowDidBecomeKey()` が `BrowserLayerView` 自身の焦点を
  /// 遷移済み `WKWebView` へ昇格させ、オーバーレイ／めくり／狭幅オーバーレイ／下層焦点中は誤昇格しないこと、
  /// およびローカルスペース表示中の workspace 切替でポップオーバーが閉じることを守る。
  @MainActor
  func testWindowDidBecomeKeyPromotesSelfFocusToWebViewAndWorkspaceSwitchClosesLocalPopover() throws
  {
    let server = try LocalLoopbackHTTPServer(routes: [
      "/home": "<!doctype html><title>Home</title><p>home</p>"
    ])
    defer { server.stop() }
    let window = OrbeWindowFake()
    let wc = try restore(
      [
        WorkspaceState(name: "a", rootPath: "/tmp", activeTab: 0, tabs: [Self.plain]),
        WorkspaceState(name: "b", rootPath: "/tmp", activeTab: 0, tabs: [Self.plain]),
      ], window: window)
    window.isKey = true
    let option = OptionHoldDriver(wc)
    let wsAIndex = try XCTUnwrap(wc.workspaces.firstIndex { $0.name == "a" })
    let wsBIndex = try XCTUnwrap(wc.workspaces.firstIndex { $0.name == "b" })
    let tabA = try XCTUnwrap(wc.activeTab)

    wc.setBrowserMode(.sheet, animated: false)
    var finishes = 0
    wc.browserView.onNavigationFinish = { finishes += 1 }
    wc.browserView.load(server.url(for: "/home"))
    pumpMain(until: { finishes >= 1 }, timeout: 5, "遷移済みページ読込")
    let webView = try XCTUnwrap(wc.browserView.webView)

    assertBecomeKeyPromotionAndGuards(
      wc: wc, tab: tabA, webView: webView, option: option, window: window)
    try assertWorkspaceSwitchPopoverClosureBySpaceKind(
      wc: wc, wsAIndex: wsAIndex, wsBIndex: wsBIndex)
  }

  @MainActor
  private func assertBecomeKeyPromotionAndGuards(
    wc: WindowController, tab: TerminalTab, webView: NSView, option: OptionHoldDriver,
    window: OrbeWindowFake
  ) {
    let browser = wc.browserView
    browser.focusBrowser()
    browser.openPopover(.profile)
    XCTAssertTrue(window.firstResponder === browser)

    // 1. ポップオーバー表示中 → 非キー化で閉鎖（self に焦点残留）→ キー復帰で WKWebView へ昇格。
    window.isKey = false
    XCTAssertFalse(browser.isPopoverOpen, "windowDidResignKey でポップオーバーが閉じる")
    XCTAssertTrue(window.firstResponder === browser)
    window.isKey = true
    XCTAssertTrue(
      window.firstResponder === webView,
      "windowDidBecomeKey で BrowserLayerView に残留していた焦点を WKWebView へ昇格する")

    // 2. ガード: 前面オーバーレイ・めくり・狭幅オーバーレイ・下層端末焦点では昇格・奪取しない。
    XCTAssertTrue(window.makeFirstResponder(browser))
    wc.showHelp()
    window.isKey = false
    window.isKey = true
    XCTAssertFalse(window.firstResponder === webView, "前面オーバーレイ表示中は昇格しない")
    wc.dismissHelp()

    XCTAssertTrue(window.makeFirstResponder(browser))
    option.hold()
    XCTAssertTrue(browser.isPeeking, "前提: ブラウザをめくり中")
    browser.windowDidBecomeKey()
    XCTAssertTrue(window.firstResponder === browser, "めくり中は windowDidBecomeKey() で昇格しない")
    option.send([])

    browser.setSheetRatio(0.40)
    layout(wc)
    browser.setSidebarOpen(true, focusingBrowser: false)
    XCTAssertTrue(browser.isSidebarOverlay)
    XCTAssertTrue(window.makeFirstResponder(browser))
    window.isKey = false
    window.isKey = true
    XCTAssertTrue(window.firstResponder === browser, "狭幅オーバーレイ開中は背後 WKWebView へ昇格しない")
    browser.setSidebarOpen(false, focusingBrowser: false)

    XCTAssertTrue(window.makeFirstResponder(tab.surface))
    window.isKey = false
    window.isKey = true
    XCTAssertTrue(window.firstResponder === tab.surface, "下層端末焦点中はブラウザへ奪わない")
  }

  @MainActor
  private func assertWorkspaceSwitchPopoverClosureBySpaceKind(
    wc: WindowController, wsAIndex: Int, wsBIndex: Int
  ) throws {
    let browser = wc.browserView
    browser.focusBrowser()
    XCTAssertEqual(wc.browserSession.store.activeSpaceSelection, .local)
    browser.openPopover(.profile)
    XCTAssertTrue(browser.isPopoverOpen)
    wc.switchWorkspace(to: wsBIndex)
    XCTAssertFalse(browser.isPopoverOpen, "ローカルスペース表示中の workspace 切替でポップオーバーが閉じる")

    // 対照: 自由スペース表示中の workspace 切替では表示スペースが変わらないため維持する。
    let free = try XCTUnwrap(wc.browserSession.store.freeSpaces.first)
    XCTAssertTrue(wc.browserSession.selectSpace(.free(free.id)))
    browser.focusBrowser()
    browser.openPopover(.profile)
    wc.switchWorkspace(to: wsAIndex)
    XCTAssertTrue(browser.isPopoverOpen, "自由スペース表示中の workspace 切替ではポップオーバーを維持する")
    browser.closePopover()
  }
}
