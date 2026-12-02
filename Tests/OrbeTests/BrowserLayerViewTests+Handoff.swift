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
    // メニュー・ツールバー・セッション直接入口でも hasLiveWebPage ガードが効く。
    XCTAssertNil(browser.session.setActiveSiteZoom(125))
    browser.openFindBar()
    browser.printActivePage()
    XCTAssertFalse(browser.reloadPage())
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
    XCTAssertNotNil(session.openTab(url: nil, activate: true))

    // フォームポップオーバー入力中に背後ページが案内カードへ遷移しても入力フォーカスと IME を奪わない。
    browser.openPopover(.createSpace)
    flush(window)
    pumpMain(
      until: {
        (window.firstResponder as? NSTextView)?.isDescendant(of: browser.popoverHost) == true
      }, timeout: 5, "フォームポップオーバー入力欄に焦点")
    let formEditor = try XCTUnwrap(window.firstResponder as? NSTextView)
    markComposing(formEditor, "にほんご")
    browser.load(externalURL)
    flush(window)
    XCTAssertTrue(browser.isShowingHandoffCard)
    XCTAssertEqual(browser.popoverState, .createSpace)
    XCTAssertTrue(window.firstResponder === formEditor, "背後遷移でフォーム入力焦点を奪わない")
    XCTAssertTrue(formEditor.hasMarkedText(), "背後遷移で IME 変換を解除しない")
    formEditor.unmarkText()
    browser.closePopover()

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

  /// 裏ページなしの案内カードでは `canGoBack == false`・`Esc` 素通し・ピン留め有効・`⌘L` 編集と別 URL 確定・
  /// 未 materialize カードでのサイトデータ消去・「今回だけ Orbe 内で開く」（狭幅オーバーレイ自動閉鎖）が成り立ち、
  /// Console 評価欄フォーカス中のカード出現でも焦点が `NSWindow` へ落ちないことを守る。
  func testHandoffCardWithoutUnderlyingPagePinURLEditOpenInAppAndConsoleFocusReclaim() throws {
    let server = try LocalLoopbackHTTPServer(routes: [
      "/watch": "<!doctype html><title>Watch</title><p>w</p>",
      "/origin": "<!doctype html><title>Origin</title><p>o</p>",
    ])
    defer { server.stop() }
    let watchURL = server.url(for: "/watch")
    let originURL = server.url(for: "/origin")
    let externalURL = URL(string: "https://www.netflix.com/watch/7")!

    let hosted = hostBrowser()
    let (window, browser) = (hosted.window, hosted.browser)
    let session = browser.session
    browser.setMode(.full, animated: false)
    browser.focusBrowser()
    XCTAssertTrue(session.setExternalHandoffHost("www.netflix.com", enabled: true))

    // 1. 裏ページなしカード: canGoBack == false・Esc 素通し・ピン留め有効・サイトデータ消去は転送先ホストで動作。
    browser.load(externalURL)
    XCTAssertTrue(browser.isShowingHandoffCard)
    XCTAssertFalse(browser.toolbar.canGoBack, "裏ページなしでは戻る無効")
    let esc = NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [],
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
      context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}",
      isARepeat: false, keyCode: 53)!
    XCTAssertFalse(browser.performKeyEquivalent(with: esc), "裏ページなしカードの Esc は素通し")
    XCTAssertTrue(browser.isShowingHandoffCard)

    browser.toggleActiveTabPin()
    XCTAssertEqual(session.store.activeTab?.section, .pinned, "裏ページなしカードはピン留め有効")
    browser.toggleActiveTabPin()
    XCTAssertEqual(session.store.activeTab?.section, .today)

    var clearedHost: String?
    session.clearSiteDataForActiveTab { clearedHost = $0 }
    pumpMain(until: { clearedHost != nil }, timeout: 5, "未 materialize 案内カードでサイトデータ消去完了")
    XCTAssertEqual(clearedHost, "www.netflix.com")

    // 2. ⌘L 編集開始でカード URL が入り Esc でカード維持、別 URL 確定でカード解除＋通常遷移。
    XCTAssertTrue(browser.performKeyEquivalent(with: .key("l")))
    XCTAssertTrue(browser.isEditingURL)
    XCTAssertEqual(browser.toolbar.editingText, externalURL.absoluteString)
    XCTAssertTrue(browser.performKeyEquivalent(with: esc))
    XCTAssertFalse(browser.isEditingURL)
    XCTAssertTrue(browser.isShowingHandoffCard)

    var finishes = 0
    browser.onNavigationFinish = { finishes += 1 }
    XCTAssertTrue(browser.commitURLEditing(originURL.absoluteString))
    pumpMain(until: { finishes >= 1 }, timeout: 5, "別 URL 確定でカード解除し読込完了")
    XCTAssertFalse(browser.isShowingHandoffCard)

    // 3. Console 評価欄フォーカス中のカード出現での焦点保護と、狭幅オーバーレイ上の onOpenInApp 動作。
    try assertConsoleFocusReclaimAndNarrowOpenInApp(
      hosted: hosted, watchURL: watchURL, externalURL: externalURL, finishes: { finishes })
  }

  private func assertConsoleFocusReclaimAndNarrowOpenInApp(
    hosted: Hosted, watchURL: URL, externalURL: URL, finishes: () -> Int
  ) throws {
    let (window, browser) = (hosted.window, hosted.browser)
    let session = browser.session
    var focusDropResponders: [String] = []
    window.onFirstResponderChange = { responder in
      let focused = window.isKeyWindow && browser.focusIsInside
      browser.setFocused(focused)
      if !focused { focusDropResponders.append(String(describing: responder)) }
    }

    browser.setConsoleOpen(true, focusingBrowser: false)
    let runtimeBeforeCard = try XCTUnwrap(browser.mountedRuntime)
    runtimeBeforeCard.consoleLog.appendConsoleEntry(level: .error, message: "underlying-err")
    XCTAssertEqual(browser.toolbar.consoleErrorCount, 1)
    XCTAssertTrue(browser.consoleModel.activeLog === runtimeBeforeCard.consoleLog)
    flush(window)
    let evalField = try XCTUnwrap(findPopoverTextField(in: browser.consoleDrawerHost))
    XCTAssertTrue(window.makeFirstResponder(evalField))
    pumpMain(
      until: {
        (window.firstResponder as? NSTextView)?.isDescendant(of: browser.consoleDrawerHost) == true
      }, timeout: 5, "前提: Console 評価欄に焦点")
    focusDropResponders.removeAll()

    browser.load(externalURL)
    flush(window)
    XCTAssertTrue(browser.isShowingHandoffCard)
    XCTAssertFalse(browser.consoleModel.canEvaluate)
    XCTAssertNil(browser.consoleModel.activeLog, "案内カード表示中は背後ページログをドロワーへ露出しない")
    XCTAssertEqual(browser.toolbar.consoleErrorCount, 0, "案内カード表示中は背後ページの赤バッジを 0 にする")
    XCTAssertEqual(
      runtimeBeforeCard.consoleLog.errorCount, 1, "背後ページの consoleLog 自体は破棄しない")
    XCTAssertFalse(browser.evaluateConsoleInput("1 + 1"), "案内カード表示中は JS 評価を拒否する")
    XCTAssertEqual(runtimeBeforeCard.canPresentJSDialog?(), false, "案内カード表示中は JS ダイアログ提示不可")

    // カード表示中にクリア操作や背後ログ追加が起きても、背後ログは消えずカード中バッジも 0 のまま。
    browser.consoleActions.onClear()
    XCTAssertEqual(runtimeBeforeCard.consoleLog.entries.count, 1, "カード表示中のクリアは背後ログを消さない")
    runtimeBeforeCard.consoleLog.appendConsoleEntry(level: .error, message: "bg-err")
    XCTAssertEqual(browser.toolbar.consoleErrorCount, 0, "カード表示中の背後エラー追加でも赤バッジを増やさない")

    // 閉鎖フェード凍結中（effectiveShowingHandoffCard == true）もログ非露出・評価不可を維持し、解除で復帰する。
    browser.handoffCardModel.frozenState = browser.session.activeHandoffState
    XCTAssertTrue(browser.session.dismissActiveHandoffCard())
    browser.syncConsoleState()
    XCTAssertTrue(browser.effectiveShowingHandoffCard)
    XCTAssertNil(browser.consoleModel.activeLog)
    XCTAssertFalse(browser.consoleModel.canEvaluate)
    XCTAssertEqual(browser.toolbar.consoleErrorCount, 0)
    XCTAssertFalse(browser.evaluateConsoleInput("1 + 1"))
    browser.handoffCardModel.frozenState = nil
    browser.syncConsoleState()
    XCTAssertTrue(browser.consoleModel.activeLog === runtimeBeforeCard.consoleLog)
    XCTAssertTrue(browser.consoleModel.canEvaluate)
    XCTAssertEqual(browser.toolbar.consoleErrorCount, 2, "カード閉鎖後は保持していた背後ページログと赤バッジが復帰する")

    // 再度カードへ遷移してフォーカス保護を確認済み。
    browser.load(externalURL)
    flush(window)
    XCTAssertFalse(browser.consoleModel.isEvalFocused, "Console 評価欄無効化時にフォーカス状態を解除する")
    XCTAssertEqual(focusDropResponders, [], "Console 評価欄無効化時に焦点が NSWindow へ落ちない")
    XCTAssertTrue(window.firstResponder === browser)
    browser.setConsoleOpen(false, focusingBrowser: false)

    // 狭幅右シートでオーバーレイサイドバー表示中に onOpenInApp を実行 → オーバーレイ閉鎖＋実読込完了。
    XCTAssertTrue(session.setExternalHandoffHost("127.0.0.1", enabled: true))
    browser.setMode(.sheet, animated: false)
    browser.setSheetRatio(0.42)
    window.setContentSize(NSSize(width: 960, height: 640))
    window.contentView?.layoutSubtreeIfNeeded()
    browser.load(watchURL)
    browser.setSidebarOpen(true)
    window.contentView?.layoutSubtreeIfNeeded()
    XCTAssertTrue(browser.isSidebarOverlay, "前提: 狭幅オーバーレイ表示中")

    let beforeInApp = finishes()
    XCTAssertEqual(session.activeHandoffState?.url, watchURL, "前提: watchURL の案内カード表示中")
    browser.handoffActions.onOpenInApp()
    pumpMain(until: { finishes() > beforeInApp }, timeout: 5, "カードから Orbe 内で読込完了")
    XCTAssertFalse(browser.isShowingHandoffCard)
    XCTAssertFalse(browser.isSidebarOverlay, "onOpenInApp 後に狭幅オーバーレイを自動で閉じる")
    XCTAssertTrue(window.firstResponder === browser.webView)
  }
}
