import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `BrowserLayerView` における外部転送案内カード表示中のツールバー固定・ショートカット抑止・
/// `⋯` メニュートグル連続操作・Find 閉鎖・Console 評価抑止・`Esc` 裏ページ復帰を守る。
extension BrowserLayerViewTests {
  /// 案内カード表示中はツールバー状態がカード URL へ固定され、ページ依存ショートカットは抑止・
  /// `⌘⇧C`/`⌘⇧O` は有効・`⋯` の常に外部トグルはメニュー維持のまま切替・`Esc` で裏ページへ復帰する。
  func testHandoffCardToolbarShortcutsMoreMenuToggleAndEscapeReturn() throws {
    let server = try LocalLoopbackHTTPServer(routes: [
      "/origin": "<!doctype html><title>Origin</title><p>findme</p>"
    ])
    defer { server.stop() }
    let originURL = server.url(for: "/origin")
    let externalURL = URL(string: "https://www.netflix.com/watch/1?utm_source=orbe&t=42")!

    let hosted = hostBrowser()
    let (window, browser) = (hosted.window, hosted.browser)
    let fake = try XCTUnwrap(browser.session.services as? BrowserToolsServicesFake)
    browser.setMode(.full, animated: false)
    browser.focusBrowser()

    // 元ページ読込＋Find＋Console を開いてから登録済みホストへ遷移する。
    var finishes = 0
    browser.onNavigationFinish = { finishes += 1 }
    browser.load(originURL)
    pumpMain(until: { finishes >= 1 }, timeout: 5, "元ページ読込完了")
    let webView = try XCTUnwrap(browser.webView)

    browser.openFindBar()
    browser.setConsoleOpen(true, focusingBrowser: false)
    XCTAssertTrue(browser.findController.isOpen)
    XCTAssertTrue(browser.consoleModel.canEvaluate)

    // ⋯ メニューから「常に外部ブラウザで開く」を ON にしてもメニューを閉じずトーストが出る。
    browser.toggleMoreMenuPopover()
    XCTAssertEqual(browser.popoverState, .moreMenu)
    browser.popoverModel.moreMenuActions.onToggleAlwaysExternal()
    XCTAssertEqual(browser.popoverState, .moreMenu, "常に外部トグルは ⋯ メニューを閉じない")
    XCTAssertTrue(browser.session.store.isExternalHandoffHost("127.0.0.1"))
    XCTAssertNotNil(browser.toastModel.message)
    // 元ドメインのルールを戻し、www.netflix.com を登録。
    browser.popoverModel.moreMenuActions.onToggleAlwaysExternal()
    XCTAssertFalse(browser.session.store.isExternalHandoffHost("127.0.0.1"))
    browser.closePopover()

    XCTAssertTrue(browser.session.setExternalHandoffHost("www.netflix.com", enabled: true))
    browser.load(externalURL)
    flush(window)

    // 1. 案内カード表示・Find 自動閉鎖・Console 評価不可・ツールバー固定・焦点は self。
    assertHandoffCardPresentationAndToolbar(browser: browser, webView: webView, window: window)

    // 2. ページ依存ショートカット抑止・⋯ 上からの保護・⌘⇧C/⌘⇧O・Esc 段階復帰。
    assertHandoffCardShortcutsAndEscapeReturn(
      browser: browser, webView: webView, window: window, fake: fake, externalURL: externalURL)
  }

  private func assertHandoffCardPresentationAndToolbar(
    browser: BrowserLayerView, webView: NSView, window: NSWindow
  ) {
    XCTAssertTrue(browser.isShowingHandoffCard)
    XCTAssertFalse(browser.handoffHost.isHidden)
    XCTAssertTrue(webView.isHidden)
    XCTAssertTrue(browser.newTabHost.isHidden)
    XCTAssertFalse(browser.findController.isOpen, "案内カード出現で Find バーが閉じる")
    XCTAssertFalse(browser.consoleModel.canEvaluate, "案内カード表示中は Console 評価を無効化")
    XCTAssertEqual(browser.toolbar.displayURL?.host, "www.netflix.com")
    XCTAssertEqual(browser.toolbar.displayURL?.isSecure, false)
    XCTAssertTrue(browser.toolbar.canGoBack, "裏ページありなので戻るが有効")
    XCTAssertFalse(browser.toolbar.canGoForward)
    XCTAssertFalse(browser.toolbar.canReloadOrStop)
    XCTAssertFalse(browser.toolbar.isLoading)
    XCTAssertTrue(window.firstResponder === browser, "裏 WebView へ焦点を当てない")
  }

  private func assertHandoffCardShortcutsAndEscapeReturn(
    browser: BrowserLayerView, webView: NSView, window: OrbeWindowFake,
    fake: BrowserToolsServicesFake, externalURL: URL
  ) {
    for event in [
      NSEvent.key("+"), .key("-"), .key("0"), .key("f"), .key("p"), .key("r"),
    ] {
      XCTAssertTrue(browser.performKeyEquivalent(with: event))
    }
    XCTAssertTrue(browser.session.store.siteZooms.isEmpty, "案内カード上で site_zooms を汚染しない")
    XCTAssertFalse(browser.findController.isOpen)
    XCTAssertTrue(fake.printedWebViewIds.isEmpty)

    browser.toggleMoreMenuPopover()
    XCTAssertTrue(browser.performKeyEquivalent(with: .key("+")))
    XCTAssertTrue(browser.session.store.siteZooms.isEmpty)
    let sectionBefore = browser.session.store.activeTab?.section
    browser.toggleActiveTabPin()
    XCTAssertEqual(
      browser.session.store.activeTab?.section, sectionBefore, "裏ページあり案内カード中はピン留め無効")
    let esc = NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [],
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
      context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}",
      isARepeat: false, keyCode: 53)!
    XCTAssertTrue(browser.performKeyEquivalent(with: esc))
    XCTAssertNil(browser.popoverState)
    XCTAssertTrue(browser.isShowingHandoffCard, "1 回目の Esc ではカードは閉じない")

    XCTAssertTrue(browser.performKeyEquivalent(with: .key("C", [.command, .shift])))
    XCTAssertEqual(fake.copiedTexts.last, "https://www.netflix.com/watch/1?t=42")
    let extCountBefore = fake.openedExternalURLs.count
    XCTAssertTrue(browser.performKeyEquivalent(with: .key("O", [.command, .shift])))
    XCTAssertEqual(fake.openedExternalURLs.count, extCountBefore + 1)
    XCTAssertEqual(fake.openedExternalURLs.last, externalURL)

    XCTAssertTrue(browser.performKeyEquivalent(with: esc))
    flush(window)
    XCTAssertFalse(browser.isShowingHandoffCard)
    XCTAssertTrue(browser.handoffHost.isHidden)
    XCTAssertFalse(webView.isHidden)
    XCTAssertTrue(browser.consoleModel.canEvaluate)
    XCTAssertEqual(browser.toolbar.displayURL?.path, "/origin")
    XCTAssertTrue(window.firstResponder === webView, "裏ページ復帰後に WebView へ焦点が戻る")
  }

  /// `newTabHost` / `handoffHost` 非表示化前に焦点が `NSWindow` へ落ちないこと（`mountRuntime` の
  /// `nil -> nil` 切替・`syncSameDisplayedTab` のカード閉鎖／新タブ離脱）を守る。
  func testHandoffFocusReclaimBeforeHidingNewTabAndCard() throws {
    let server = try LocalLoopbackHTTPServer(routes: [
      "/origin": "<!doctype html><title>Origin</title><p>ok</p>"
    ])
    defer { server.stop() }
    let originURL = server.url(for: "/origin")
    let externalURL = URL(string: "https://www.netflix.com/watch/99")!

    let hosted = hostBrowser()
    let (window, browser) = (hosted.window, hosted.browser)
    let session = browser.session
    var focusDropResponders: [String] = []
    window.onFirstResponderChange = { responder in
      let focused = window.isKeyWindow && browser.focusIsInside
      browser.setFocused(focused)
      if !focused { focusDropResponders.append(String(describing: responder)) }
    }

    browser.setMode(.full, animated: false)
    browser.focusBrowser()
    XCTAssertTrue(session.setExternalHandoffHost("www.netflix.com", enabled: true))

    // 1. mountRuntime の nil -> nil 切替（新タブ入力欄焦点 → 未 materialize 登録ドメインタブ）で焦点が落ちない。
    let passiveTab = try XCTUnwrap(session.openTab(url: externalURL, activate: false))
    browser.openNewTab()
    flush(window)
    pumpMain(
      until: {
        (window.firstResponder as? NSTextView)?.isDescendant(of: browser.newTabHost) == true
      }, "前提: 新タブ入力欄に焦点")
    XCTAssertNil(browser.webView)
    focusDropResponders.removeAll()

    XCTAssertTrue(session.selectTab(passiveTab.id))
    XCTAssertNil(browser.webView)
    XCTAssertTrue(browser.isShowingHandoffCard)
    XCTAssertTrue(browser.newTabHost.isHidden)
    XCTAssertEqual(focusDropResponders, [], "newTabHost 非表示化前に焦点が NSWindow へ落ちない")
    XCTAssertTrue(window.firstResponder === browser)

    // 2・3. syncSameDisplayedTab の案内カード閉鎖および新タブ離脱でも NSWindow へ落ちない。
    try assertSameTabFocusReclaimBeforeHiding(
      hosted: hosted, originURL: originURL, externalURL: externalURL,
      resetDrops: { focusDropResponders.removeAll() },
      drops: { focusDropResponders })
  }

  private func assertSameTabFocusReclaimBeforeHiding(
    hosted: Hosted, originURL: URL, externalURL: URL,
    resetDrops: () -> Void, drops: () -> [String]
  ) throws {
    let (window, browser) = (hosted.window, hosted.browser)
    let session = browser.session
    var finishes = 0
    browser.onNavigationFinish = { finishes += 1 }
    let tab = try XCTUnwrap(session.openTab(url: nil, activate: true))
    browser.load(originURL)
    pumpMain(until: { finishes >= 1 }, timeout: 5, "元ページ読込完了")
    let webView = try XCTUnwrap(browser.webView)

    browser.load(externalURL)
    XCTAssertTrue(browser.isShowingHandoffCard)
    let cardFocusProbe = NSTextField(frame: NSRect(x: 0, y: 0, width: 40, height: 20))
    browser.handoffHost.addSubview(cardFocusProbe)
    defer { cardFocusProbe.removeFromSuperview() }
    XCTAssertTrue(window.makeFirstResponder(cardFocusProbe))
    resetDrops()

    browser.goBack()
    XCTAssertFalse(browser.isShowingHandoffCard)
    XCTAssertTrue(browser.handoffHost.isHidden)
    XCTAssertEqual(drops(), [], "handoffHost 非表示化前に焦点が NSWindow へ落ちない")
    XCTAssertTrue(window.firstResponder === webView, "案内カード閉鎖後に裏 WebView へ焦点が戻る")

    let runtime = try XCTUnwrap(session.runtimes[tab.id])
    browser.newTabHost.isHidden = false
    let newTabProbe = NSTextField(frame: NSRect(x: 0, y: 0, width: 40, height: 20))
    browser.newTabHost.addSubview(newTabProbe)
    defer { newTabProbe.removeFromSuperview() }
    XCTAssertTrue(window.makeFirstResponder(newTabProbe))
    resetDrops()

    browser.mountRuntime(runtime)
    XCTAssertTrue(browser.newTabHost.isHidden)
    XCTAssertEqual(drops(), [], "同一タブの新タブ離脱前に焦点が NSWindow へ落ちない")
    XCTAssertTrue(window.firstResponder === webView, "新タブ離脱後に WebView へ焦点が戻る")
  }

  /// 案内カードのトグル操作はポップオーバー・URL 編集を閉じてブラウザへ焦点を揃える。
  func testHandoffCardToggleClosesPopoverAndURLEditingAndRestoresFocus() throws {
    let externalURL = URL(string: "https://www.netflix.com/watch/99")!
    let hosted = hostBrowser()
    let (window, browser) = (hosted.window, hosted.browser)
    let session = browser.session

    browser.setMode(.full, animated: false)
    browser.focusBrowser()
    XCTAssertTrue(session.setExternalHandoffHost("www.netflix.com", enabled: true))
    browser.load(externalURL)
    XCTAssertTrue(browser.isShowingHandoffCard)

    browser.openPopover(.moreMenu)
    XCTAssertEqual(browser.popoverState, .moreMenu)
    browser.handoffActions.onToggleAlwaysExternal()
    XCTAssertNil(browser.popoverState, "案内カードトグルはポップオーバーを閉じる")
    XCTAssertFalse(session.store.isExternalHandoffHost("www.netflix.com"))
    XCTAssertTrue(window.firstResponder === browser)

    browser.beginURLEditing()
    XCTAssertTrue(browser.isEditingURL)
    browser.handoffActions.onToggleAlwaysExternal()
    XCTAssertFalse(browser.isEditingURL, "案内カードトグルは URL 編集を終了する")
    XCTAssertTrue(session.store.isExternalHandoffHost("www.netflix.com"))
    XCTAssertTrue(window.firstResponder === browser)
  }
}
