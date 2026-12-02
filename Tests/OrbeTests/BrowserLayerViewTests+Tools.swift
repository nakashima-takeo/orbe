import AppKit
import OrbeTestSupport
import WebKit
import XCTest

@testable import Orbe

/// `BrowserLayerView` のページ操作ツール統合——URL 全幅編集と Google 検索・`⌘⌥I` での編集終了と焦点復帰・
/// ユーティリティポップオーバー（`⋯`/ダウンロード）の連続操作とキーボード実行後の WebView 焦点復帰・
/// Find バー（`⌘F`/`Enter`/`Shift+Enter`）・Console ドロワー（評価欄・タブ切替退避・赤バッジ）・
/// ビュー内 JS ダイアログ（提示ゲート・キュー連続遷移焦点・割り込みキャンセル）を守る。
///
/// 壊れると何が起きるか。URL 編集中に `⌘⌥I` を押しても全幅編集が解除されず焦点が迷子になる、
/// `⋯`/ダウンロードからショートカット実行後にページ操作が効かなくなる、Console→Network 切替で
/// ブラウザ焦点が外れる、あるいは JS ダイアログのキュー連続遷移や割り込み解除が機能しない。
extension BrowserLayerViewTests {
  /// ツールバー URL 欄・新タブ欄からの Google 検索解決（狭幅オーバーレイ閉鎖含む）、URL 編集中ボタン非ヒット、
  /// および URL 編集中 `⌘⌥I` で URL 編集を終了してブラウザ本体へ焦点を揃える契約を守る。
  func testURLSearchResolutionHitBlockingAndCommandOptionIFocusContract() throws {
    let server = try LocalLoopbackHTTPServer(routes: [
      "/home": "<!doctype html><title>Home</title><p>home</p>"
    ])
    defer { server.stop() }
    let hosted = hostBrowser()
    let (window, browser) = (hosted.window, hosted.browser)
    browser.setMode(.full, animated: false)
    browser.focusBrowser()
    loadAndWait(browser, url: server.url(for: "/home"))

    // 1. URL 編集中は背後に畳まれた他ボタン（左端サイドバーボタン等）へ実クリックが通らない。
    placeOffscreen(window)
    browser.beginURLEditing()
    flush(window)
    let sidebarBefore = browser.isSidebarOpen
    clickWindowPoint(NSPoint(x: 20, y: stageSize.height - 18), in: window)
    XCTAssertEqual(browser.isSidebarOpen, sidebarBefore, "URL 編集中は畳まれたサイドバーボタンが反応しない")

    // 2. URL 編集中に ⌘⌥I を押すと、URL 編集を終了し Console を開いて焦点が WebView へ揃う。
    browser.beginURLEditing()
    flush(window)
    XCTAssertTrue(browser.isEditingURL)
    XCTAssertTrue(browser.performKeyEquivalent(with: .key("i", [.command, .option])))
    flush(window)
    XCTAssertFalse(browser.isEditingURL, "⌘⌥I でツールバー URL 編集を終了する")
    XCTAssertTrue(browser.consoleModel.isOpen)
    XCTAssertTrue(window.firstResponder === browser.webView, "⌘⌥I 後に WebView へ焦点を揃える")

    // 3. ツールバー URL 欄と新タブ欄で通常語句を確定すると Google 検索 URL へ遷移要求される（狭幅オーバーレイも閉じる）。
    browser.setMode(.sheet, animated: false)
    browser.setSheetRatio(0.40)
    hosted.stage.layoutSubtreeIfNeeded()
    browser.setSidebarOpen(true)
    XCTAssertTrue(browser.isSidebarOverlay, "前提: 狭幅オーバーレイ表示中")
    XCTAssertTrue(browser.commitURLEditing("swift concurrency"))
    XCTAssertFalse(browser.isSidebarOpen, "検索確定で狭幅オーバーレイが閉じる")
    XCTAssertEqual(
      browser.session.activeRuntime?.lastRequestedURL?.absoluteString,
      "https://www.google.com/search?q=swift%20concurrency")

    browser.openNewTab()
    XCTAssertFalse(browser.commitNewTabURL("javascript: alert(1)"), "危険スキームは新タブでも拒否")
    XCTAssertTrue(browser.commitNewTabURL("Error: 404"))
    XCTAssertEqual(
      browser.session.activeRuntime?.lastRequestedURL?.absoluteString,
      "https://www.google.com/search?q=Error:%20404")
  }

  /// `⋯` メニューの連続操作（表示倍率・ピン留め切替は維持）、ユーティリティポップオーバーから
  /// キーボード実行した操作後の `WKWebView` 焦点復帰、ダウンロードトグル、設定転送、トースト非対話を守る。
  func testUtilityPopoversContinuousActionsAndKeyboardFocusRestoration() throws {
    let server = try LocalLoopbackHTTPServer(routes: [
      "/article": "<!doctype html><title>Art</title><p>body</p>"
    ])
    defer { server.stop() }
    let hosted = hostBrowser()
    let (window, browser) = (hosted.window, hosted.browser)
    var windowCommands: [WindowCommand] = []
    browser.onWindowCommand = { windowCommands.append($0) }
    browser.setMode(.full, animated: false)
    browser.focusBrowser()
    let tracked = URL(string: "\(server.url(for: "/article").absoluteString)?id=7&utm_source=x")!
    loadAndWait(browser, url: tracked)
    let webView = try XCTUnwrap(browser.webView)
    let fake = try XCTUnwrap(browser.session.services as? BrowserToolsServicesFake)

    // 1. ⋯ メニュー表示中の ⌘+/-/0 とピン留め切替はメニューを閉じずに連続実行できる。
    browser.toggleMoreMenuPopover()
    XCTAssertEqual(browser.popoverState, .moreMenu)
    XCTAssertTrue(window.firstResponder === browser, "前提: ポップオーバー表示中は self へ焦点退避")
    XCTAssertTrue(browser.performKeyEquivalent(with: .key("+")))
    XCTAssertEqual(browser.popoverState, .moreMenu, "⋯ 表示中の ⌘+ はメニューを維持する")
    XCTAssertEqual(browser.session.activeZoomPercent, 110)

    browser.popoverModel.moreMenuActions.onTogglePin()
    XCTAssertEqual(browser.popoverState, .moreMenu, "ピン留め切替もメニューを維持する")
    XCTAssertEqual(browser.session.store.activeTab?.section, .pinned)
    XCTAssertNotNil(browser.toastModel.message)
    XCTAssertNil(
      browser.toastHost.hitTest(NSPoint(x: 10, y: 10)), "トーストオーバーレイは完全に非対話")

    // 2. ⋯ メニューからキーボードで ⌘⇧C / ⌘P / ⌘⇧O を実行すると閉鎖＋WebView へ焦点が戻る。
    XCTAssertTrue(browser.performKeyEquivalent(with: .key("C", [.command, .shift])))
    XCTAssertNil(browser.popoverState)
    XCTAssertTrue(window.firstResponder === webView, "⌘⇧C 実行後に WebView へ焦点が戻る")
    XCTAssertEqual(fake.copiedTexts.last, "\(server.url(for: "/article").absoluteString)?id=7")

    browser.toggleMoreMenuPopover()
    XCTAssertTrue(browser.performKeyEquivalent(with: .key("p")))
    XCTAssertNil(browser.popoverState)
    XCTAssertTrue(window.firstResponder === webView, "⌘P 実行後に WebView へ焦点が戻る")
    XCTAssertEqual(fake.printedWebViewIds.last, ObjectIdentifier(webView))

    // 3. ダウンロード一覧の ⌘J トグル閉鎖と、開中からの ⌘+ 実行後の WebView 焦点復帰。
    XCTAssertTrue(browser.performKeyEquivalent(with: .key("j")))
    XCTAssertEqual(browser.popoverState, .downloads)
    XCTAssertTrue(browser.performKeyEquivalent(with: .key("j")))
    XCTAssertNil(browser.popoverState)
    XCTAssertTrue(window.firstResponder === webView, "⌘J トグル閉鎖後に WebView へ焦点が戻る")

    browser.openDownloadsPopover()
    XCTAssertTrue(browser.performKeyEquivalent(with: .key("+")))
    XCTAssertNil(browser.popoverState, "ダウンロード一覧中の ⌘+ は閉じて実行する")
    XCTAssertTrue(window.firstResponder === webView, "閉鎖＋実行後に WebView へ焦点が戻る")
    XCTAssertEqual(browser.session.activeZoomPercent, 125)

    // 4. ⋯ → 設定… およびキーボード .closePopoverAndForward は閉鎖＋WebView 焦点復帰してから転送する。
    browser.toggleMoreMenuPopover()
    browser.popoverModel.moreMenuActions.onOpenSettings()
    XCTAssertNil(browser.popoverState)
    XCTAssertEqual(windowCommands, [.showSettings])

    browser.toggleMoreMenuPopover()
    XCTAssertTrue(browser.performKeyEquivalent(with: .key(",")))
    XCTAssertNil(browser.popoverState)
    XCTAssertEqual(windowCommands, [.showSettings, .showSettings])
    XCTAssertTrue(
      window.firstResponder === webView,
      ".closePopoverAndForward で焦点非移動コマンド後も WebView へ焦点が戻る")
  }

  /// Find バー（`⌘F`・`Enter`/`Shift+Enter` 循環・タブ切替閉鎖）と Console ドロワー
  /// （評価欄・`selectConsoleTab(.network)` 退避による焦点維持・`contentStage`/`contentView` 分離）を守る。
  func testFindBarAndConsoleDrawerUIIntegrationAndTabSwitchFocusReclaim() throws {
    let server = try LocalLoopbackHTTPServer(routes: [
      "/p": "<!doctype html><body><p>alpha one, alpha two, alpha three</p></body>"
    ])
    defer { server.stop() }
    let hosted = hostBrowser()
    let (window, browser) = (hosted.window, hosted.browser)
    browser.setMode(.full, animated: false)
    browser.focusBrowser()

    // 未遷移タブでは ⌘F 不発。
    XCTAssertTrue(browser.performKeyEquivalent(with: .key("f")))
    XCTAssertFalse(browser.findController.isOpen, "未遷移タブでは Find バーを開かない")

    loadAndWait(browser, url: server.url(for: "/p"))
    XCTAssertTrue(browser.performKeyEquivalent(with: .key("f")))
    flush(window)
    XCTAssertTrue(browser.findController.isOpen)
    let findEditor = try waitFieldEditor(in: browser.findBarHost, window: window, "Find 入力欄")

    // Find 入力欄への実入力バインディング経由の即時検索 + Enter / Shift+Enter 循環 + 開中再 ⌘F 位置保持。
    replaceAll("alpha", in: findEditor)
    XCTAssertEqual(browser.findController.query, "alpha")
    pumpMain(until: { browser.findController.totalMatches == 3 }, timeout: 5, "3 件一致")
    XCTAssertEqual(browser.findController.displayCurrentNumber, 1)
    deliverKeyDown(plainKey("\r", keyCode: 36, in: window), to: window)
    pumpMain(until: { browser.findController.displayCurrentNumber == 2 }, timeout: 5, "Enter で次へ")
    browser.focusBrowser()
    XCTAssertTrue(browser.performKeyEquivalent(with: .key("f")))
    _ = try waitFieldEditor(in: browser.findBarHost, window: window, "開中再 ⌘F で Find 入力欄へ再フォーカス")
    XCTAssertEqual(browser.findController.displayCurrentNumber, 2, "開中再 ⌘F で現在一致位置を保持")
    deliverKeyDown(plainKey("\r", keyCode: 36, flags: [.shift], in: window), to: window)
    pumpMain(
      until: { browser.findController.displayCurrentNumber == 1 }, timeout: 5, "Shift+Enter で前へ")

    // Console 併用時の contentStage / contentView 分離＋Console 評価欄フォーカス中の Network 切替退避。
    XCTAssertTrue(browser.performKeyEquivalent(with: .key("i", [.command, .option])))
    flush(window)
    XCTAssertFalse(browser.contentView.frame.intersects(browser.findBarHost.frame))
    XCTAssertFalse(browser.contentView.frame.intersects(browser.consoleDrawerHost.frame))
    try assertConsoleEvalAndNetworkTabFocusReclaim(browser: browser, window: window)

    // タブ切替で Find バーが自動閉鎖される。
    browser.openNewTab()
    XCTAssertFalse(browser.findController.isOpen, "タブ切替で Find バーが閉じる")
    XCTAssertTrue(browser.findBarHost.isHidden)
  }

  /// ビュー内 JS ダイアログの提示拒否条件、同一タブの 2 件連続キュー遷移時の `jsDialogHost` 焦点維持、
  /// `Return`/`Esc`/抑止チェック、および割り込み操作による待機ダイアログ即時キャンセルを守る。
  func testInViewJSDialogGatingQueueFocusTransitionAndInterruptCancellations() throws {
    let server = try LocalLoopbackHTTPServer(routes: [
      "/dlg": "<!doctype html><body><p>dialog</p></body>"
    ])
    defer { server.stop() }
    let hosted = hostBrowser()
    let (window, browser) = (hosted.window, hosted.browser)
    browser.setMode(.full, animated: false)
    browser.focusBrowser()
    loadAndWait(browser, url: server.url(for: "/dlg"))
    let runtime = try XCTUnwrap(browser.session.activeRuntime)

    // 1. 提示可否ゲート: 通常ページ＋焦点＋キーウィンドウ＋ホストオーバーレイなしのみ true。
    XCTAssertTrue(browser.canPresentJSDialog(forTab: runtime.tabId))
    window.isKey = false
    XCTAssertFalse(browser.canPresentJSDialog(forTab: runtime.tabId), "非キーウィンドウでは拒否")
    window.isKey = true
    var hostOverlay = true
    browser.isHostOverlayPresented = { hostOverlay }
    XCTAssertFalse(browser.canPresentJSDialog(forTab: runtime.tabId), "前面オーバーレイ表示中は拒否")
    hostOverlay = false
    window.makeFirstResponder(hosted.underlay)
    XCTAssertFalse(browser.canPresentJSDialog(forTab: runtime.tabId), "ブラウザ非焦点時は拒否")
    browser.focusBrowser()
    browser.setPeeking(true, animated: false)
    XCTAssertFalse(browser.canPresentJSDialog(forTab: runtime.tabId))
    browser.setPeeking(false, animated: false)
    browser.toggleMoreMenuPopover()
    XCTAssertFalse(browser.canPresentJSDialog(forTab: runtime.tabId))
    browser.closePopover()
    browser.beginURLEditing()
    XCTAssertFalse(browser.canPresentJSDialog(forTab: runtime.tabId))
    browser.cancelURLEditing()

    // 2. 1 件目提示中でも同一タブの 2 件目キュー積みを許可し、1 件目応答で 2 件目へ切り替わり jsDialogHost に焦点維持。
    var r1: BrowserJSDialogResponse?
    var r2: BrowserJSDialogResponse?
    var r3: BrowserJSDialogResponse?
    runtime.dialogQueue.enqueue(kind: .confirm(message: "one"), originHost: "127.0.0.1") { r1 = $0 }
    XCTAssertTrue(browser.hasActiveJSDialog)
    XCTAssertTrue(
      browser.canPresentJSDialog(forTab: runtime.tabId),
      "1 件目提示中でも同一タブの待機キュー追加を許可する")
    runtime.dialogQueue.enqueue(kind: .confirm(message: "two"), originHost: "127.0.0.1") { r2 = $0 }
    runtime.dialogQueue.enqueue(kind: .alert(message: "three"), originHost: "127.0.0.1") { r3 = $0 }
    XCTAssertTrue(window.firstResponder === browser.jsDialogHost)

    // 非入力中 Return で 1 件目確定 → 2 件目へ遷移し jsDialogHost へ再フォーカスされる。
    XCTAssertTrue(browser.performKeyEquivalent(with: plainKey("\r", keyCode: 36, in: window)))
    XCTAssertEqual(r1, .ok(promptText: nil))
    XCTAssertTrue(browser.hasActiveJSDialog)
    XCTAssertEqual(browser.dialogModel.presentation?.kind, .confirm(message: "two"))
    XCTAssertTrue(
      window.firstResponder === browser.jsDialogHost,
      "連続遷移した 2 件目のダイアログでも jsDialogHost へ焦点が維持される")

    // Esc で 2 件目取消 → 3 件目提示中にポップオーバー開始の割り込みで 3 件目が即キャンセル。
    XCTAssertTrue(browser.performKeyEquivalent(with: plainKey("\u{1B}", keyCode: 53, in: window)))
    XCTAssertEqual(r2, .cancel)
    XCTAssertEqual(browser.dialogModel.presentation?.kind, .alert(message: "three"))
    browser.toggleMoreMenuPopover()
    XCTAssertEqual(r3, .cancel, "ポップオーバー開始で待機中ダイアログを即キャンセルする")
    XCTAssertFalse(browser.hasActiveJSDialog)
    browser.closePopover()

    // 3. 抑止チェック結線・非ユーザー応答キャンセル後の WebView 焦点復帰・割り込みキャンセル。
    assertJSDialogInterruptCancellations(browser: browser, runtime: runtime, window: window)
  }

  // MARK: - 補助

  private func assertConsoleEvalAndNetworkTabFocusReclaim(
    browser: BrowserLayerView, window: OrbeWindowFake
  ) throws {
    var droppedOutsideBrowser = false
    window.onFirstResponderChange = { responder in
      guard let view = responder as? NSView, view === browser || view.isDescendant(of: browser)
      else {
        droppedOutsideBrowser = true
        return
      }
    }
    flush(window)
    let evalField = try XCTUnwrap(findPopoverTextField(in: browser.consoleDrawerHost))
    XCTAssertTrue(window.makeFirstResponder(evalField))
    let evalEditor = try waitFieldEditor(
      in: browser.consoleDrawerHost, window: window, "Console 評価欄に焦点")

    // 実 NSTextView への入力＋Enter 確定で JS 評価実行とクリアが結線されている。
    replaceAll("1 + 2", in: evalEditor)
    deliverKeyDown(plainKey("\r", keyCode: 36, in: window), to: window)
    XCTAssertEqual(evalEditor.string, "", "Console 評価欄の Enter 確定で field editor が即時クリアされる")
    XCTAssertEqual(browser.consoleModel.evalText, "")
    XCTAssertTrue(window.firstResponder === evalEditor, "Enter 確定後も連続評価のため評価欄に留まる")
    pumpMain(
      until: {
        browser.mountedRuntime?.consoleLog.entries.contains {
          $0.level == .evalResult && $0.message == "3"
        } == true
      },
      timeout: 5, "Console 評価欄の Enter 確定で評価結果 3 が記録される")

    // 評価欄フォーカス中に Network タブへ切り替えると、破棄前退避を経て WKWebView へ焦点が復帰する。
    browser.selectConsoleTab(.network)
    flush(window)
    XCTAssertFalse(droppedOutsideBrowser, "Console→Network タブ切替でブラウザ焦点が落下しない")
    XCTAssertTrue(browser.focusIsInside)
    XCTAssertFalse(browser.isEditingConsoleEval)
    XCTAssertTrue(window.firstResponder === browser.webView, "Console→Network 切替後は WKWebView へ復帰する")

    // URL 欄編集中に Console フィルタ・クリア・Inspector・タブ切替を押すと URL 編集を終了し WKWebView へ復帰する。
    browser.selectConsoleTab(.console)
    for action in [
      { browser.consoleActions.onSelectFilter(.errors) },
      { browser.consoleActions.onClear() },
      { browser.consoleActions.onOpenSafariInspector() },
      { browser.consoleActions.onSelectTab(.network) },
    ] {
      browser.beginURLEditing()
      _ = try waitFieldEditor(in: browser.barHost, window: window, "URL 欄編集中")
      action()
      XCTAssertFalse(browser.isEditingURL, "Console 非入力ボタン操作で URL 編集を終了する")
      XCTAssertTrue(window.firstResponder === browser.webView, "非入力ボタン操作後は WKWebView へ復帰する")
    }
    browser.consoleActions.onSelectFilter(.all)
    browser.selectConsoleTab(.console)

    // Find バー非入力中の前後ボタン（onNext / onPrevious）は WKWebView へ焦点を復帰させる。
    browser.openFindBar()
    browser.findController.updateQuery("hello")
    XCTAssertTrue(window.makeFirstResponder(browser))
    XCTAssertFalse(browser.isEditingFind)
    browser.findBarActions.onNext()
    XCTAssertTrue(window.firstResponder === browser.webView)
    XCTAssertTrue(window.makeFirstResponder(browser))
    browser.findBarActions.onPrevious()
    XCTAssertTrue(window.firstResponder === browser.webView)
    browser.closeFindBar(focusingBrowser: true)

    // 狭幅オーバーレイサイドバー表示中に Console を開くとオーバーレイが自動閉鎖される。
    browser.setConsoleOpen(false, focusingBrowser: false)
    browser.setMode(.sheet, animated: false)
    browser.setSheetRatio(0.40)  // 400pt < 520pt
    browser.setSidebarOpen(true, focusingBrowser: false)
    XCTAssertTrue(browser.isSidebarOverlay)
    browser.setConsoleOpen(true, focusingBrowser: true)
    XCTAssertFalse(browser.isSidebarOverlay, "Console 開放で狭幅オーバーレイサイドバーが自動閉鎖される")
    XCTAssertTrue(browser.consoleModel.isOpen)
    browser.setMode(.full, animated: false)
    browser.setSidebarOpen(false, focusingBrowser: false)
  }

  private func assertJSDialogInterruptCancellations(
    browser: BrowserLayerView, runtime: BrowserTabRuntime, window: OrbeWindowFake
  ) {
    browser.focusBrowser()
    var cancelledByPeek = false
    runtime.dialogQueue.enqueue(kind: .alert(message: "peek"), originHost: "127.0.0.1") {
      if $0 == .cancel { cancelledByPeek = true }
    }
    XCTAssertTrue(window.firstResponder === browser.jsDialogHost)
    browser.setPeeking(true, animated: false)
    XCTAssertTrue(cancelledByPeek, "めくり開始で待機ダイアログを即キャンセル")
    XCTAssertTrue(
      window.firstResponder === runtime.webView,
      "非ユーザー応答キャンセル後に firstResponder が BrowserLayerView へ取り残されず WebView へ戻る")
    browser.setPeeking(false, animated: false)

    // setFocused(false) および windowDidResignKey() で待機中ダイアログを即時キャンセル。
    browser.setFocused(true)
    var cancelledByUnfocus = false
    runtime.dialogQueue.enqueue(kind: .alert(message: "blur"), originHost: "127.0.0.1") {
      if $0 == .cancel { cancelledByUnfocus = true }
    }
    browser.setFocused(false)
    XCTAssertTrue(cancelledByUnfocus, "非焦点化で待機ダイアログを即キャンセル")

    browser.setFocused(true)
    var cancelledByResignKey = false
    runtime.dialogQueue.enqueue(kind: .alert(message: "resign"), originHost: "127.0.0.1") {
      if $0 == .cancel { cancelledByResignKey = true }
    }
    browser.windowDidResignKey()
    XCTAssertTrue(cancelledByResignKey, "ウィンドウ非キー化で待機ダイアログを即キャンセル")
    browser.setFocused(true)

    var cancelledByDrag = false
    runtime.dialogQueue.enqueue(kind: .alert(message: "drag"), originHost: "127.0.0.1") {
      if $0 == .cancel { cancelledByDrag = true }
    }
    browser.dragDidStart()
    browser.dragDidEnd(cancelled: true)
    XCTAssertTrue(cancelledByDrag, "ドラッグ開始で待機ダイアログを即キャンセル")

    // タブ切替による割り込みキャンセル。
    var cancelledByTabSwitch = false
    runtime.dialogQueue.enqueue(kind: .alert(message: "switch"), originHost: "127.0.0.1") {
      if $0 == .cancel { cancelledByTabSwitch = true }
    }
    let otherTab = browser.session.openTab(section: .today, url: nil, activate: true)
    XCTAssertTrue(cancelledByTabSwitch, "タブ切替で旧タブの待機ダイアログを即キャンセル")
    if let otherTab { _ = browser.session.closeTab(otherTab.id, recordClosed: false) }
    _ = browser.session.selectTab(runtime.tabId)
    browser.focusBrowser()

    // 抑止チェック結線: suppressFurther = true で確定すると後続が即キャンセルされる。
    var suppressedAfter = false
    runtime.dialogQueue.enqueue(kind: .alert(message: "s1"), originHost: "127.0.0.1") { _ in }
    browser.dialogModel.suppressFurther = true
    browser.dialogModel.confirmCurrent()
    runtime.dialogQueue.enqueue(kind: .alert(message: "s2"), originHost: "127.0.0.1") {
      if $0 == .cancel { suppressedAfter = true }
    }
    XCTAssertTrue(suppressedAfter, "抑止チェック結線により同一文書の後続ダイアログが即キャンセルされる")
    runtime.dialogQueue.resetForNewDocument()

    var cancelledByCommandB = false
    runtime.dialogQueue.enqueue(kind: .alert(message: "close"), originHost: "127.0.0.1") {
      if $0 == .cancel { cancelledByCommandB = true }
    }
    XCTAssertTrue(browser.performKeyEquivalent(with: .key("b")))
    XCTAssertTrue(cancelledByCommandB, "⌘B で待機ダイアログを即キャンセル")
  }

  func loadAndWait(_ browser: BrowserLayerView, url: URL) {
    var finished = false
    browser.onNavigationFinish = { finished = true }
    browser.load(url)
    pumpMain(until: { finished }, timeout: 5, "\(url.path) 読込完了")
  }

  private func waitFieldEditor(in host: NSView, window: NSWindow, _ label: String) throws
    -> NSTextView
  {
    flush(window)
    pumpMain(
      until: { (window.firstResponder as? NSTextView)?.isDescendant(of: host) == true },
      timeout: 5, label)
    return try XCTUnwrap(window.firstResponder as? NSTextView)
  }

  func plainKey(
    _ chars: String, keyCode: UInt16, flags: NSEvent.ModifierFlags = [], in window: NSWindow
  ) -> NSEvent {
    NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: flags,
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
      context: nil, characters: chars, charactersIgnoringModifiers: chars,
      isARepeat: false, keyCode: keyCode)!
  }
}
