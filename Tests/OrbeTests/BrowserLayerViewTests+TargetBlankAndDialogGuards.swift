import AppKit
import OrbeTestSupport
import WebKit
import XCTest

@testable import Orbe

/// `target="_blank"` の新規 `TODAY` タブ作成（`PINNED`/`Favorites` 保全・外部ホスト案内カード維持）と
/// JS ダイアログのアクティブタブ検証および遮断状態確定後 `cancelAll` 順序を守る。
extension BrowserLayerViewTests {
  private struct BlockedTargetBlankCase {
    let label: String
    let js: String
    let ack: String
  }

  private struct TargetBlankCheckContext {
    let browser: BrowserLayerView
    let webView: WKWebView
    let spy: BrowserNavigationPolicySpy
    let uiSpy: BrowserUIDelegateSpy
    let mainURL: URL
    let tabsBefore: Int
    let openNewTabCalls: () -> Int
    let finishCount: () -> Int
  }

  struct OriginFrameBlankPair {
    let displayedURL: URL
    let blockedFrameId: String
    let blockedAck: String
    let allowedFrameId: String
    let allowedAck: String
    let expectedPath: String
  }

  func assertBlockedAndAllowedTargetBlankPaths(
    browser: BrowserLayerView, runtime: BrowserTabRuntime, spy: BrowserNavigationPolicySpy,
    mainURL: URL, finishCount: @escaping () -> Int
  ) throws {
    let webView = runtime.webView
    let uiSpy = BrowserUIDelegateSpy(target: runtime)
    webView.uiDelegate = uiSpy
    defer {
      withExtendedLifetime(uiSpy) {}
      if !runtime.isInvalidated { webView.uiDelegate = runtime }
    }
    var openNewTabCalls = 0
    let originalOpen = runtime.onOpenNewTabRequest
    runtime.onOpenNewTabRequest = { request in
      openNewTabCalls += 1
      originalOpen?(request)
    }
    defer { runtime.onOpenNewTabRequest = originalOpen }

    let ctx = TargetBlankCheckContext(
      browser: browser, webView: webView, spy: spy, uiSpy: uiSpy, mainURL: mainURL,
      tabsBefore: browser.session.store.tabs.count,
      openNewTabCalls: { openNewTabCalls }, finishCount: finishCount)
    assertNonHTTPTargetBlankCancelledByPolicy(ctx)
    try assertUIDelegateCreateWebViewValidatesHTTPNavigationURL(
      runtime: runtime, mainFrame: try XCTUnwrap(spy.capturedMainFrame), validURL: mainURL)
    assertCreateWebViewBlockedPaths(ctx)
    XCTAssertEqual(browser.toolbar.displayURL?.path, "/main")
    try assertSameOriginIframeTargetBlankOpensTodayTab(ctx)
  }

  private func assertUIDelegateCreateWebViewValidatesHTTPNavigationURL(
    runtime: BrowserTabRuntime, mainFrame: WKFrameInfo, validURL: URL
  ) throws {
    XCTAssertTrue(mainFrame.isMainFrame, "前提: 捕捉した本物のメインフレーム WKFrameInfo を用いる")
    XCTAssertEqual(mainFrame.securityOrigin.host, validURL.host)

    var directRequests: [URL?] = []
    let savedOpen = runtime.onOpenNewTabRequest
    runtime.onOpenNewTabRequest = { directRequests.append($0.url) }
    defer { runtime.onOpenNewTabRequest = savedOpen }

    let rejectedURLs: [(String, URL)] = [
      ("不正ポート HTTP", try XCTUnwrap(URL(string: "http://127.0.0.1:0/bad"))),
      ("about:blank", try XCTUnwrap(URL(string: "about:blank"))),
      ("file:", try XCTUnwrap(URL(string: "file:///etc/passwd"))),
      ("不正ホスト HTTP", try XCTUnwrap(URL(string: "http://./bad"))),
    ]
    for (label, url) in rejectedURLs {
      let action = TargetBlankNavigationActionFake(url: url, sourceFrame: mainFrame)
      let created = runtime.webView(
        runtime.webView, createWebViewWith: runtime.webView.configuration, for: action,
        windowFeatures: WKWindowFeatures())
      XCTAssertNil(created, "\(label): createWebViewWith は常に nil を返す")
      XCTAssertTrue(
        directRequests.isEmpty, "\(label): isValidHTTPNavigationURL ガードで新規タブ要求を抑止する")
    }

    let validAction = TargetBlankNavigationActionFake(url: validURL, sourceFrame: mainFrame)
    let created = runtime.webView(
      runtime.webView, createWebViewWith: runtime.webView.configuration, for: validAction,
      windowFeatures: WKWindowFeatures())
    XCTAssertNil(created)
    XCTAssertEqual(directRequests, [validURL], "対の肯定: 有効な HTTP(S) URL は新規タブ要求を発火する")
  }

  private func assertNonHTTPTargetBlankCancelledByPolicy(_ ctx: TargetBlankCheckContext) {
    let cancelByPolicySteps: [(String, String)] = [
      ("about:blank", "document.getElementById('blank').click();"),
      ("data:", "document.getElementById('data').click();"),
      ("カスタムスキーム", "document.getElementById('custom').click();"),
    ]
    for (label, js) in cancelByPolicySteps {
      let decisionsBefore = ctx.spy.decisions.count
      let uiBefore = ctx.uiSpy.createWebViewRequests.count
      ctx.webView.evaluateJavaScript(js)
      pumpMain(
        until: { ctx.spy.decisions.count > decisionsBefore }, timeout: 5,
        "\(label) の target=_blank が decidePolicyFor へ到達する")
      nextTurn()
      XCTAssertEqual(
        ctx.spy.decisions.count, decisionsBefore + 1, "\(label): decidePolicyFor は 1 回のみ")
      XCTAssertEqual(ctx.spy.decisions.last?.policy, .cancel, "\(label): 非 HTTP(S) は .cancel")
      XCTAssertEqual(
        ctx.uiSpy.createWebViewRequests.count, uiBefore, "\(label): createWebViewWith へ進まない")
      XCTAssertEqual(ctx.openNewTabCalls(), 0)
      XCTAssertEqual(ctx.browser.session.store.tabs.count, ctx.tabsBefore)
    }
  }

  private func assertCreateWebViewBlockedPaths(_ ctx: TargetBlankCheckContext) {
    let blockedCreateSteps: [BlockedTargetBlankCase] = [
      BlockedTargetBlankCase(
        label: "クロスオリジン iframe",
        js: "document.getElementById('crossFrame').contentWindow.postMessage('go', '*');",
        ack: "cross-clicked"),
      BlockedTargetBlankCase(
        label: "sandbox iframe",
        js: "document.getElementById('sandFrame').contentWindow.postMessage('go', '*');",
        ack: "sand-clicked"),
    ]
    for step in blockedCreateSteps {
      let uiBefore = ctx.uiSpy.createWebViewRequests.count
      let decisionsBefore = ctx.spy.decisions.count
      ctx.webView.evaluateJavaScript(step.js)
      waitForJS(
        "return await window.__waitFor(() => window.__acks.includes('\(step.ack)'));",
        in: ctx.webView, "\(step.label) クリック実行完了")
      pumpMain(
        until: { ctx.uiSpy.createWebViewRequests.count > uiBefore }, timeout: 5,
        "\(step.label) の target=_blank が createWebViewWith へ実到達する")
      nextTurn()
      XCTAssertEqual(
        ctx.openNewTabCalls(), 0, "\(step.label): UIDelegate 層で遮断され新規タブ要求へ進まない")
      XCTAssertEqual(
        ctx.spy.decisions.count, decisionsBefore + 1,
        "\(step.label): 初期 targetFrame == nil の 1 回以降 decidePolicyFor を増やさない")
      XCTAssertEqual(
        ctx.browser.session.store.tabs.count, ctx.tabsBefore, "\(step.label): 新規タブを作らない")
      XCTAssertEqual(ctx.webView.url, ctx.mainURL)
      XCTAssertEqual(ctx.finishCount(), 1)
    }
  }

  private func assertSameOriginIframeTargetBlankOpensTodayTab(
    _ ctx: TargetBlankCheckContext
  ) throws {
    let originTabId = try XCTUnwrap(ctx.browser.session.store.activeTab?.id)
    XCTAssertTrue(ctx.browser.session.moveTab(originTabId, to: .pinned))
    let uiBeforeSame = ctx.uiSpy.createWebViewRequests.count
    ctx.webView.evaluateJavaScript(
      "document.getElementById('sameFrame').contentWindow.postMessage('go', '*');")
    waitForJS(
      "return await window.__waitFor(() => window.__acks.includes('same-clicked'));",
      in: ctx.webView, "同一オリジン iframe クリック実行完了")
    pumpMain(
      until: { ctx.finishCount() >= 2 }, timeout: 5, "同一オリジン iframe の target=_blank が新規タブで開く")
    XCTAssertGreaterThan(ctx.uiSpy.createWebViewRequests.count, uiBeforeSame)
    XCTAssertEqual(ctx.openNewTabCalls(), 1)
    XCTAssertEqual(ctx.webView.url, ctx.mainURL)
    XCTAssertEqual(ctx.browser.session.store.tab(id: originTabId)?.section, .pinned)
    XCTAssertEqual(ctx.browser.session.store.tab(id: originTabId)?.url, ctx.mainURL)
    XCTAssertEqual(ctx.browser.session.store.activeTab?.section, .today)
    XCTAssertNotEqual(ctx.browser.session.store.activeTab?.id, originTabId)
    XCTAssertEqual(ctx.browser.webView?.url?.path, "/same-target")
  }

  func assertCrossOriginBlockedAndSameOriginOpensTodayTab(
    browser: BrowserLayerView, runtime: BrowserTabRuntime, spy: BrowserNavigationPolicySpy,
    pair: OriginFrameBlankPair, finishCount: () -> Int
  ) throws {
    let webView = runtime.webView
    let uiSpy = BrowserUIDelegateSpy(target: runtime)
    webView.uiDelegate = uiSpy
    defer {
      withExtendedLifetime(uiSpy) {}
      if !runtime.isInvalidated { webView.uiDelegate = runtime }
    }
    let uiBeforeBlocked = uiSpy.createWebViewRequests.count
    let decisionsBeforeBlocked = spy.decisions.count
    let tabsBeforeBlocked = browser.session.store.tabs.count
    triggerCrossOriginIframeBlankClick(
      frameId: pair.blockedFrameId, ack: pair.blockedAck, in: webView)
    pumpMain(
      until: { uiSpy.createWebViewRequests.count > uiBeforeBlocked }, timeout: 5,
      "異オリジン iframe の target=_blank が createWebViewWith へ実到達する")
    nextTurn()
    XCTAssertEqual(
      spy.decisions.count, decisionsBeforeBlocked + 1,
      "初期 targetFrame == nil の 1 回以降 decidePolicyFor を増やさない")
    XCTAssertEqual(browser.session.store.tabs.count, tabsBeforeBlocked, "遮断時に新規タブを作らない")
    XCTAssertEqual(webView.url, pair.displayedURL)

    let originTabId = try XCTUnwrap(browser.session.store.activeTab?.id)
    let uiBeforeAllowed = uiSpy.createWebViewRequests.count
    let finishBeforeAllowed = finishCount()
    triggerCrossOriginIframeBlankClick(
      frameId: pair.allowedFrameId, ack: pair.allowedAck, in: webView)
    pumpMain(
      until: { finishCount() > finishBeforeAllowed }, timeout: 5,
      "同一オリジン iframe の target=_blank が新規タブで開く")
    XCTAssertGreaterThan(uiSpy.createWebViewRequests.count, uiBeforeAllowed)
    XCTAssertEqual(webView.url, pair.displayedURL)
    XCTAssertNotEqual(browser.session.store.activeTab?.id, originTabId)
    XCTAssertEqual(browser.session.store.activeTab?.section, .today)
    XCTAssertEqual(browser.webView?.url?.path, pair.expectedPath)
    XCTAssertTrue(browser.session.selectTab(originTabId))
  }

  /// `Favorites` タブからの `target="_blank"` は元タブを上書きせず新規 `TODAY` タブを作成し、
  /// 外部自動転送登録ホスト宛ての `target="_blank"` は新規タブを作らず元タブに案内カードを維持する。
  func testTargetBlankCreatesTodayTabPreservingFavoriteAndKeepsHandoffCardForExternalHost() throws {
    let server = try LocalLoopbackHTTPServer(routes: [
      "/dest": "<!doctype html><title>Dest</title><p>dest</p>",
      "/ext": "<!doctype html><title>Ext</title><p>ext</p>",
    ])
    defer { server.stop() }
    let extURL = URL(string: "http://localhost:\(server.port)/ext")!
    let originServer = try LocalLoopbackHTTPServer(routes: [
      "/origin": """
      <!doctype html><title>FavOrigin</title>
      <a id='inapp' href='\(server.url(for: "/dest").absoluteString)' target='_blank'>inapp</a>
      <a id='ext' href='\(extURL.absoluteString)' target='_blank'>ext</a>
      """
    ])
    defer { originServer.stop() }

    let hosted = hostBrowser()
    let browser = hosted.browser
    let session = browser.session
    let free = try XCTUnwrap(session.store.freeSpaces.first)
    XCTAssertTrue(session.selectSpace(.free(free.id)))
    browser.setMode(.full, animated: false)
    browser.focusBrowser()

    let originURL = originServer.url(for: "/origin")
    let favTab = try XCTUnwrap(
      session.openTab(in: free.id, section: .favorite, url: originURL, activate: true))
    var finishes = 0
    browser.onNavigationFinish = { finishes += 1 }
    pumpMain(until: { finishes >= 1 && browser.committedURL == originURL }, timeout: 5, "元ページ完了")

    // 1. 通常 URL の target="_blank": 元 Favorites タブを保全し、新規 TODAY タブを作成・遷移する。
    let tabsBefore = session.store.tabs(in: free.id).count
    browser.webView?.evaluateJavaScript("document.getElementById('inapp').click();")
    pumpMain(until: { finishes >= 2 }, timeout: 5, "新規 TODAY タブの読込完了")
    XCTAssertEqual(session.store.tabs(in: free.id).count, tabsBefore + 1)
    let created = try XCTUnwrap(session.store.activeTab)
    XCTAssertNotEqual(created.id, favTab.id)
    XCTAssertEqual(created.section, .today)
    XCTAssertEqual(browser.committedURL, server.url(for: "/dest"))
    XCTAssertEqual(session.store.tab(id: favTab.id)?.section, .favorite, "元 Favorites 区分を保全")
    XCTAssertEqual(session.store.tab(id: favTab.id)?.url, originURL, "元 Favorites URL を上書きしない")

    // 2. 外部自動転送登録ホストへの target="_blank": 新規タブを作らず元タブに案内カードを出す。
    XCTAssertTrue(session.selectTab(favTab.id))
    XCTAssertTrue(session.setExternalHandoffHost("localhost", enabled: true))
    let countBeforeExt = session.store.tabs(in: free.id).count
    browser.webView?.evaluateJavaScript("document.getElementById('ext').click();")
    pumpMain(until: { session.activeHandoffState?.url == extURL }, timeout: 5, "外部ホスト案内カード表示")
    XCTAssertEqual(session.store.tabs(in: free.id).count, countBeforeExt, "外部転送時は新規タブを作らない")
    XCTAssertEqual(session.store.activeTab?.id, favTab.id)
    XCTAssertEqual(session.activeHandoffState?.hasUnderlyingPage, true)
  }

  /// `canPresentJSDialog` が非アクティブタブを拒否すること、およびポップオーバー開始・URL 編集開始・
  /// ブラウザ閉鎖・タブ切替の 4 経路すべてで遮断状態を確定してから `cancelAll()` を呼ぶことを守る。
  func testJSDialogActiveTabGuardAndBlockingStateSettledBeforeCancelAll() throws {
    let server = try LocalLoopbackHTTPServer(routes: [
      "/a": "<!doctype html><title>A</title><p>a</p>",
      "/b": "<!doctype html><title>B</title><p>b</p>",
    ])
    defer { server.stop() }
    let hosted = hostBrowser()
    let browser = hosted.browser
    let session = browser.session
    browser.setMode(.full, animated: false)
    browser.focusBrowser()

    loadAndWait(browser, url: server.url(for: "/a"))
    let tabA = try XCTUnwrap(session.store.activeTab)
    let runtimeA = try XCTUnwrap(session.runtimes[tabA.id])
    let tabB = try XCTUnwrap(session.openTab(url: server.url(for: "/b"), activate: false))
    let runtimeB = try XCTUnwrap(session.ensureRuntime(for: tabB))

    // 1. アクティブタブ検証: ビュー側コールバックが true でも非アクティブタブは canPresentJSDialog == false。
    XCTAssertEqual(runtimeA.canPresentJSDialog?(), true, "前提: アクティブタブは提示可能")
    let originalHook = session.canPresentJSDialogForTab
    session.canPresentJSDialogForTab = { _ in true }
    XCTAssertEqual(runtimeA.canPresentJSDialog?(), true)
    XCTAssertEqual(
      runtimeB.canPresentJSDialog?(), false, "非アクティブタブは canPresentJSDialog で拒否される")
    session.canPresentJSDialogForTab = originalHook

    // 2. 4 経路すべてで遮断状態の確定後に cancelAll() が走り、同期再入時の canPresentJSDialog も false。
    try assertStateSettledBeforeCancelAll(
      in: browser, runtime: runtimeA, label: "openPopover",
      checkSettled: { browser.popoverState == .profile },
      trigger: { browser.openPopover(.profile) })
    browser.closePopover()

    try assertStateSettledBeforeCancelAll(
      in: browser, runtime: runtimeA, label: "beginURLEditing",
      checkSettled: { browser.isEditingURL },
      trigger: { browser.beginURLEditing() })
    browser.cancelURLEditing()

    try assertStateSettledBeforeCancelAll(
      in: browser, runtime: runtimeA, label: "setMode(.closed)",
      checkSettled: { browser.mode == .closed },
      trigger: { browser.setMode(.closed, animated: false) })
    browser.setMode(.full, animated: false)
    browser.focusBrowser()

    try assertStateSettledBeforeCancelAll(
      in: browser, runtime: runtimeA, label: "tabSwitch",
      checkSettled: { browser.displayedTabId == tabB.id },
      trigger: { _ = session.selectTab(tabB.id) })
  }

  private func assertStateSettledBeforeCancelAll(
    in browser: BrowserLayerView, runtime: BrowserTabRuntime, label: String,
    checkSettled: @escaping @MainActor () -> Bool, trigger: () -> Void
  ) throws {
    var cancelled = false
    var settledDuringCancel = false
    var canPresentDuringCancel = true
    runtime.dialogQueue.enqueue(kind: .alert(message: label), originHost: "127.0.0.1") { _ in
      cancelled = true
      settledDuringCancel = checkSettled()
      canPresentDuringCancel = runtime.canPresentJSDialog?() ?? true
    }
    XCTAssertTrue(browser.hasActiveJSDialog, "\(label) 前提: ダイアログ待機中")
    trigger()
    XCTAssertTrue(cancelled, "\(label): cancelAll で待機中ダイアログが即時キャンセルされる")
    XCTAssertTrue(settledDuringCancel, "\(label): 遮断状態の確定後に cancelAll が呼ばれる")
    XCTAssertFalse(canPresentDuringCancel, "\(label): cancelAll 中の同期再入では提示許可が false")
  }
}
