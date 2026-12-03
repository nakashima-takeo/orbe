import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 案内カードアクション 3 経路（外部再送・裏ページ復帰・背景タップ）・背景余白の実クリック到達・
/// URL ボックス認証情報除去／サニタイズ・アニメーション付き閉鎖フェード中のカード＆ツールバー凍結を守る。
extension BrowserLayerViewTests {
  /// 単体 `BrowserHandoffCardView` の背景余白実クリックが `ScrollView` に遮られず `onTapBackground` へ届き、
  /// 統合 `BrowserLayerView` の `onOpenExternal`・`onReturnToUnderlyingPage`・`onTapBackground` が
  /// ポップオーバー・URL 編集・狭幅オーバーレイを片付けて焦点を揃える。
  func testHandoffCardActionsAndBackgroundRealClick() throws {
    let server = try LocalLoopbackHTTPServer(routes: [
      "/origin": "<!doctype html><title>Origin</title><p>ok</p>"
    ])
    defer { server.stop() }
    let originURL = server.url(for: "/origin")
    let externalURL = URL(string: "https://www.netflix.com/watch/10")!

    // 1. 単体 BrowserHandoffCardView 余白実クリック → actions.onTapBackground 到達。
    assertStandaloneHandoffBackgroundClick(externalURL: externalURL)

    // 2. 統合 BrowserLayerView: onOpenExternal / onTapBackground / onReturnToUnderlyingPage。
    let hosted = hostBrowser()
    let (window, browser) = (hosted.window, hosted.browser)
    let fake = try XCTUnwrap(browser.session.services as? BrowserToolsServicesFake)
    browser.setMode(.sheet, animated: false)
    browser.setSheetRatio(0.42)
    window.setContentSize(NSSize(width: 960, height: 640))
    window.contentView?.layoutSubtreeIfNeeded()
    browser.focusBrowser()

    var finishes = 0
    browser.onNavigationFinish = { finishes += 1 }
    browser.load(originURL)
    pumpMain(until: { finishes >= 1 }, timeout: 5, "元ページ読込完了")
    let webView = try XCTUnwrap(browser.webView)

    XCTAssertTrue(browser.session.setExternalHandoffHost("www.netflix.com", enabled: true))
    browser.load(externalURL)
    flush(window)
    XCTAssertTrue(browser.isShowingHandoffCard)

    assertHandoffBackgroundAndExternalCleanup(
      browser: browser, window: window, fake: fake, externalURL: externalURL)

    // onReturnToUnderlyingPage: 狭幅オーバーレイも閉じて裏 WebView へ焦点を戻す。
    browser.setSidebarOpen(true)
    window.contentView?.layoutSubtreeIfNeeded()
    XCTAssertTrue(browser.isSidebarOverlay, "前提: 狭幅オーバーレイ表示中")
    browser.handoffActions.onReturnToUnderlyingPage()
    flush(window)
    XCTAssertFalse(browser.isShowingHandoffCard)
    XCTAssertFalse(browser.isSidebarOverlay, "裏ページ復帰で狭幅オーバーレイを自動で閉じる")
    XCTAssertTrue(window.firstResponder === webView, "裏ページ復帰で WebView へ焦点を戻す")
  }

  private func assertHandoffBackgroundAndExternalCleanup(
    browser: BrowserLayerView, window: NSWindow, fake: BrowserToolsServicesFake, externalURL: URL
  ) {
    // onTapBackground: ポップオーバー閉鎖と URL 編集終了を独立ステップ＋前提アサートで検証する。
    browser.openPopover(.moreMenu)
    XCTAssertEqual(browser.popoverState, .moreMenu, "前提: ポップオーバー表示中")
    browser.handoffActions.onTapBackground()
    XCTAssertNil(browser.popoverState, "背景タップでポップオーバーを閉じる")
    XCTAssertTrue(window.firstResponder === browser)

    browser.beginURLEditing()
    XCTAssertTrue(browser.isEditingURL, "前提: URL 編集中")
    browser.handoffActions.onTapBackground()
    XCTAssertFalse(browser.isEditingURL, "背景タップで URL 編集を終了する")
    XCTAssertTrue(window.firstResponder === browser)

    // onOpenExternal: ポップオーバー閉鎖と URL 編集終了を独立ステップ＋前提アサートで検証する。
    let extBefore = fake.openedExternalURLs.count
    browser.openPopover(.moreMenu)
    XCTAssertEqual(browser.popoverState, .moreMenu, "前提: 外部再送前にポップオーバー表示中")
    browser.handoffActions.onOpenExternal()
    XCTAssertNil(browser.popoverState, "外部再送でポップオーバーを閉じる")
    XCTAssertEqual(fake.openedExternalURLs.count, extBefore + 1)
    XCTAssertEqual(fake.openedExternalURLs.last, externalURL)

    browser.beginURLEditing()
    XCTAssertTrue(browser.isEditingURL, "前提: 外部再送前に URL 編集中")
    browser.handoffActions.onOpenExternal()
    XCTAssertFalse(browser.isEditingURL, "外部再送で URL 編集を終了する")
    XCTAssertEqual(fake.openedExternalURLs.count, extBefore + 2)
    XCTAssertEqual(fake.openedExternalURLs.last, externalURL)
  }

  private func assertStandaloneHandoffBackgroundClick(externalURL: URL) {
    let probeWindow = OrbeWindowFake(
      contentRect: NSRect(x: 0, y: 0, width: 640, height: 520), styleMask: [.borderless],
      backing: .buffered, defer: false)
    probeWindow.isReleasedWhenClosed = false
    probeWindow.isKey = true
    holdUntilTestEnds(probeWindow)
    addTeardownBlock { MainActor.assumeIsolated { probeWindow.contentView = nil } }

    let session = BrowserSession(
      store: BrowserStore.inMemory(language: .ja), services: BrowserToolsServicesFake())
    defer { session.stop(flushingActiveTab: false) }
    session.start(initialWorkspaceId: UUID(), workspaceName: "orbe")
    session.setBrowserOpen(true)
    _ = session.setExternalHandoffHost("www.netflix.com", enabled: true)
    _ = session.load(externalURL)

    let actions = BrowserHandoffCardActions()
    var tapCount = 0
    actions.onTapBackground = { tapCount += 1 }
    let viewHost = BrowserHandoffCardHost(
      rootView: BrowserHandoffCardView(
        model: BrowserHandoffCardModel(), session: session,
        localization: LocalizationStore(language: .ja), actions: actions))
    viewHost.frame = NSRect(x: 0, y: 0, width: 640, height: 520)
    probeWindow.contentView = viewHost
    viewHost.layoutSubtreeIfNeeded()
    placeOffscreen(probeWindow)
    CATransaction.flush()
    flush(probeWindow)
    probeWindow.displayIfNeeded()
    CATransaction.flush()
    flush(probeWindow)

    clickWindowPoint(NSPoint(x: 600, y: 40), in: probeWindow)
    XCTAssertEqual(
      tapCount, 1, "BrowserHandoffCardView 背景余白の実クリックが ScrollView に遮られず届く")
  }

  /// URL ボックス表示用サニタイザが `user:password@` を除去し、Bidi・制御文字を無害化する。
  func testHandoffCardSanitizedDisplayURLStripsUserinfoAndControlChars() throws {
    let withCredentials = try XCTUnwrap(
      URL(string: "https://alice:s3cr3t@www.netflix.com/watch/1?t=42"))
    XCTAssertEqual(
      BrowserHandoffCardView.sanitizedDisplayURL(withCredentials),
      "https://www.netflix.com/watch/1?t=42",
      "認証情報（user:password@）を除去して実ホストを表示する")

    let withUserOnly = try XCTUnwrap(URL(string: "https://evil.com@www.netflix.com/path"))
    XCTAssertEqual(
      BrowserHandoffCardView.sanitizedDisplayURL(withUserOnly),
      "https://www.netflix.com/path",
      "偽ドメイン風の userinfo も除去する")

    let withPasswordOnly = try XCTUnwrap(URL(string: "https://:secret@www.netflix.com/path"))
    XCTAssertEqual(
      BrowserHandoffCardView.sanitizedDisplayURL(withPasswordOnly),
      "https://www.netflix.com/path",
      "password のみの userinfo も除去する")

    let withEmptyUserInfo = try XCTUnwrap(URL(string: "https://@www.netflix.com/path"))
    XCTAssertEqual(
      BrowserHandoffCardView.sanitizedDisplayURL(withEmptyUserInfo),
      "https://www.netflix.com/path",
      "空の userinfo (@) も除去する")

    let withBidi = try XCTUnwrap(URL(string: "https://www.netflix.com/a%E2%80%AEb"))
    XCTAssertEqual(
      BrowserHandoffCardView.sanitizedDisplayURL(withBidi),
      "https://www.netflix.com/a%E2%80%AEb",
      "パーセントエンコード済み Bidi はそのまま保持し生制御文字へ戻さない")
    XCTAssertEqual(
      BrowserURLInput.sanitizeForDisplay("https://www.netflix.com/a\u{202E}b\u{200E}c\u{0007}"),
      "https://www.netflix.com/a%E2%80%AEb%E2%80%8Ec%07",
      "生 Bidi・制御文字は表示用サニタイズで確実にパーセントエンコードされる")
  }

  /// 案内カード表示中にアニメーション付き閉鎖（`setMode(.closed, animated: true)`）すると、
  /// 閉鎖フェード中はカード表示とツールバー表示が凍結され新タブ画面・裏ページへ一瞬切り替わらない。
  func testHandoffClosingFadeFreezesCardAndToolbarUntilComplete() throws {
    let externalURL = URL(string: "https://www.netflix.com/watch/77")!
    let hosted = hostBrowser(reduceMotion: false)
    let (window, browser) = (hosted.window, hosted.browser)
    browser.setMode(.sheet, animated: false)
    browser.focusBrowser()
    XCTAssertTrue(browser.session.setExternalHandoffHost("www.netflix.com", enabled: true))

    browser.load(externalURL)
    flush(window)
    XCTAssertTrue(browser.isShowingHandoffCard)
    XCTAssertEqual(browser.toolbar.displayURL?.host, "www.netflix.com")

    browser.setMode(.closed, animated: true)
    XCTAssertTrue(browser.isFading, "前提: アニメーション付き閉鎖フェードが開始される")
    XCTAssertNotNil(browser.handoffCardModel.frozenState, "閉鎖フェード中はカード状態を凍結する")
    XCTAssertFalse(browser.handoffHost.isHidden, "閉鎖フェード中にカードが一瞬消えない")
    XCTAssertTrue(browser.newTabHost.isHidden, "閉鎖フェード中に新タブ画面へ切り替わらない")
    XCTAssertEqual(
      browser.toolbar.displayURL?.host, "www.netflix.com", "閉鎖フェード中はツールバー表示も凍結する")
    XCTAssertFalse(browser.toolbar.canReloadOrStop, "閉鎖フェード中は canReloadOrStop も false に凍結する")

    pumpMain(until: { !browser.isFading }, timeout: 2, "閉鎖フェード完了")
    XCTAssertNil(browser.handoffCardModel.frozenState, "フェード完了後に凍結を解除する")
    XCTAssertTrue(browser.handoffHost.isHidden)
    XCTAssertTrue(browser.sheetView.isHidden)

    // 確定済み裏ページ上にカードを重ねた閉鎖フェード: 凍結中は裏 WebView とツールバーが戻らず、完了後に復元される。
    try assertUnderlyingPageClosingFadeFreezesAndRestores(
      browser: browser, window: window, externalURL: externalURL)
  }

  private func assertUnderlyingPageClosingFadeFreezesAndRestores(
    browser: BrowserLayerView, window: NSWindow, externalURL: URL
  ) throws {
    let server = try LocalLoopbackHTTPServer(routes: [
      "/origin": "<!doctype html><title>Origin</title><p>ok</p>"
    ])
    defer { server.stop() }
    let originURL = server.url(for: "/origin")

    browser.setMode(.sheet, animated: false)
    browser.focusBrowser()
    _ = browser.session.openTab(url: nil, activate: true)
    var finishes = 0
    browser.onNavigationFinish = { finishes += 1 }
    browser.load(originURL)
    pumpMain(until: { finishes >= 1 }, timeout: 5, "確定済み裏ページの読込完了")
    let runtime = try XCTUnwrap(browser.session.activeRuntime)
    let webView = try XCTUnwrap(browser.webView)
    runtime.consoleLog.appendConsoleEntry(level: .error, message: "underlying-fade-err")
    XCTAssertEqual(browser.toolbar.consoleErrorCount, 1, "前提: 裏ページに赤バッジ 1 件")

    browser.load(externalURL)
    flush(window)
    XCTAssertTrue(browser.isShowingHandoffCard)
    XCTAssertTrue(webView.isHidden, "前提: カード表示中は裏 WebView が隠れている")
    XCTAssertEqual(browser.toolbar.displayURL?.host, "www.netflix.com")
    XCTAssertFalse(browser.toolbar.canReloadOrStop)
    XCTAssertEqual(browser.toolbar.consoleErrorCount, 0)

    browser.setMode(.closed, animated: true)
    XCTAssertTrue(browser.isFading, "前提: 裏ページありの閉鎖フェード開始")
    XCTAssertNotNil(browser.handoffCardModel.frozenState)
    XCTAssertFalse(browser.handoffHost.isHidden, "閉鎖フェード中はカード表示を凍結する")
    XCTAssertTrue(webView.isHidden, "閉鎖フェード中は裏 WebView が一瞬露出しない")
    XCTAssertEqual(
      browser.toolbar.displayURL?.host, "www.netflix.com",
      "閉鎖フェード中は裏ページ URL へ戻らず転送先 URL に凍結する")
    XCTAssertFalse(browser.toolbar.canReloadOrStop, "閉鎖フェード中は再読込ボタンも凍結する")
    XCTAssertNil(browser.consoleModel.activeLog, "閉鎖フェード凍結中は背後 Console ログを露出しない")
    XCTAssertFalse(browser.consoleModel.canEvaluate)
    XCTAssertEqual(browser.toolbar.consoleErrorCount, 0)
    XCTAssertFalse(browser.evaluateConsoleInput("1 + 1"))
    browser.consoleActions.onClear()
    XCTAssertEqual(runtime.consoleLog.entries.count, 1, "閉鎖フェード凍結中のクリアは背後ログを消さない")

    pumpMain(until: { !browser.isFading }, timeout: 2, "裏ページあり閉鎖フェード完了")
    XCTAssertNil(browser.handoffCardModel.frozenState)
    XCTAssertTrue(browser.handoffHost.isHidden)
    XCTAssertFalse(webView.isHidden, "フェード完了後に裏 WebView 表示を復元する")
    XCTAssertEqual(browser.toolbar.rawURL, originURL.absoluteString, "フェード完了後に裏ページ URL を復元する")
    XCTAssertTrue(browser.toolbar.canReloadOrStop, "フェード完了後に canReloadOrStop を復元する")
    XCTAssertTrue(
      browser.consoleModel.activeLog === runtime.consoleLog,
      "フェード完了の clearClosingHandoffFreezeIfNeeded() で背後 Console が自動復帰する")
    XCTAssertEqual(browser.toolbar.consoleErrorCount, 1, "フェード完了後に背後赤バッジが自動復帰する")
  }

  /// 案内カード表示・未 materialize タブ・実ページ遷移の 3 状態すべてで、`toolbar.rawURL`・
  /// `beginURLEditing()`（`⌘L`）・`runtime.rawURL` から認証情報（`user:password@`）を除去することを守る。
  func testToolbarRawURLAndURLEditingStripCredentialsAcrossStates() throws {
    let server = try LocalLoopbackHTTPServer(routes: [
      "/cred": "<!doctype html><title>Cred</title><p>ok</p>"
    ])
    defer { server.stop() }
    let hosted = hostBrowser()
    let browser = hosted.browser
    let session = browser.session
    browser.setMode(.sheet, animated: false)
    browser.focusBrowser()

    // 1. 案内カード表示: 認証付き転送先 URL から user:password@ を除去する。
    XCTAssertTrue(session.setExternalHandoffHost("www.netflix.com", enabled: true))
    let handoffCredURL = try XCTUnwrap(
      URL(string: "https://alice:s3cr3t@www.netflix.com/watch/cred"))
    browser.load(handoffCredURL)
    XCTAssertEqual(browser.toolbar.rawURL, "https://www.netflix.com/watch/cred")
    browser.beginURLEditing()
    XCTAssertEqual(browser.toolbar.editingText, "https://www.netflix.com/watch/cred")
    browser.cancelURLEditing()

    // 2. 未 materialize タブ（閉鎖中に URL 付きタブを選択）: toolbar.rawURL と displayURL から認証情報を除去する。
    browser.setMode(.closed, animated: false)
    let space = try XCTUnwrap(session.store.activeSpace)
    let unmatURL = try XCTUnwrap(URL(string: "https://bob:hidden@example.com/unmat?k=1"))
    let unmatTab = try XCTUnwrap(
      session.store.openTab(in: space.id, section: .today, url: unmatURL, activate: false).value)
    XCTAssertTrue(session.selectTab(unmatTab.id))
    XCTAssertNil(session.runtimes[unmatTab.id], "前提: 閉鎖中のため未 materialize")
    XCTAssertEqual(browser.toolbar.rawURL, "https://example.com/unmat?k=1")
    XCTAssertEqual(browser.toolbar.displayURL?.raw, "https://example.com/unmat?k=1")

    // 3. 実ページ遷移: runtime.rawURL / toolbar.rawURL / ⌘L 編集テキストのすべてから認証情報を除去する。
    browser.setMode(.sheet, animated: false)
    browser.focusBrowser()
    _ = try XCTUnwrap(session.openTab(url: nil, activate: true))
    let liveCredURL = try XCTUnwrap(
      URL(string: "http://carol:pass123@127.0.0.1:\(server.port)/cred"))
    let expectedLive = "http://127.0.0.1:\(server.port)/cred"
    var finishes = 0
    browser.onNavigationFinish = { finishes += 1 }
    browser.load(liveCredURL)
    pumpMain(until: { finishes >= 1 }, timeout: 6, "認証付きローカルページ読込完了")
    let runtime = try XCTUnwrap(session.activeRuntime)
    XCTAssertEqual(runtime.rawURL, expectedLive)
    XCTAssertEqual(browser.toolbar.rawURL, expectedLive)
    browser.beginURLEditing()
    XCTAssertEqual(browser.toolbar.editingText, expectedLive)
    browser.cancelURLEditing()
  }

  func assertHandoffCardIsolatesConsoleState(
    browser: BrowserLayerView, runtimeBeforeCard: BrowserTabRuntime
  ) {
    XCTAssertTrue(browser.isShowingHandoffCard)
    XCTAssertFalse(browser.consoleModel.canEvaluate)
    XCTAssertNil(browser.consoleModel.activeLog, "案内カード表示中は背後ページログをドロワーへ露出しない")
    XCTAssertEqual(browser.toolbar.consoleErrorCount, 0, "案内カード表示中は背後ページの赤バッジを 0 にする")
    XCTAssertEqual(
      runtimeBeforeCard.consoleLog.errorCount, 1, "背後ページの consoleLog 自体は破棄しない")
    XCTAssertFalse(browser.evaluateConsoleInput("1 + 1"), "案内カード表示中は JS 評価を拒否する")
    XCTAssertEqual(runtimeBeforeCard.canPresentJSDialog?(), false, "案内カード表示中は JS ダイアログ提示不可")

    browser.consoleActions.onClear()
    XCTAssertEqual(runtimeBeforeCard.consoleLog.entries.count, 1, "カード表示中のクリアは背後ログを消さない")
    runtimeBeforeCard.consoleLog.appendConsoleEntry(level: .error, message: "bg-err")
    XCTAssertEqual(browser.toolbar.consoleErrorCount, 0, "カード表示中の背後エラー追加でも赤バッジを増やさない")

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
  }
}
