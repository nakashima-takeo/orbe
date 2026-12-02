import Foundation
import OrbeTestSupport
import WebKit
import XCTest

@testable import Orbe

/// 外部転送案内カード表示中のダウンロード遮断・自動外部起動ゲート・未コミットランタイム 2 段階解放・
/// 確定済み裏ページのサブリソース保護および離脱無損失復帰・`deleteProfile` の一時バイパス消去を守る。
extension BrowserSessionTests {
  /// 案内カード表示中は裏 `WKWebView` からの `<a download>` を `.cancel` で遮断し、
  /// カード閉鎖後に同じリンクで正常ダウンロードできることを守る。
  func testHandoffUnderlyingDownloadBlockedWhileCardVisible() throws {
    let pageHTML = """
      <!doctype html><title>Origin</title>
      <a id='dl' href='/payload' download='secret.txt'>dl</a>
      """
    let server = try LocalLoopbackHTTPServer(responses: [
      "/origin": .html(pageHTML),
      "/payload": .response(
        status: "200 OK", contentType: "text/plain; charset=utf-8", body: Data("ok-dl".utf8)),
    ])
    defer { server.stop() }

    let store = BrowserStore.inMemory(language: .ja)
    let fake = BrowserToolsServicesFake()
    let session = BrowserSession(store: store, services: fake)
    defer { session.stop(flushingActiveTab: false) }
    session.start(initialWorkspaceId: UUID(), workspaceName: "orbe")
    session.setBrowserOpen(true)

    var finishes = 0
    session.onActiveNavigationFinish = { finishes += 1 }
    XCTAssertTrue(session.load(server.url(for: "/origin")))
    pumpMain(until: { finishes >= 1 }, timeout: 5, "元ページ読込完了")

    let runtime = try XCTUnwrap(session.activeRuntime)
    let spy = BrowserNavigationPolicySpy(target: runtime)
    runtime.webView.navigationDelegate = spy
    defer { runtime.webView.navigationDelegate = runtime }

    XCTAssertTrue(session.setExternalHandoffHost("www.netflix.com", enabled: true))
    XCTAssertTrue(session.load(URL(string: "https://www.netflix.com/watch/1")!))
    XCTAssertNotNil(session.activeHandoffState)
    XCTAssertEqual(runtime.canStartDownload?(), false, "案内カード表示中はダウンロード禁止")

    // カード表示中に裏 WebView から <a download> を発火 → decidePolicyFor で .cancel され保存されない。
    let decisionsBefore = spy.actionDecisions.count
    runtime.webView.evaluateJavaScript("document.getElementById('dl').click();")
    pumpMain(
      until: {
        spy.actionDecisions.dropFirst(decisionsBefore).contains {
          $0.url?.path == "/payload" && $0.policy == .cancel
        }
      }, timeout: 5, "カード表示中の裏 <a download> が .cancel で遮断される")
    nextTurn()
    XCTAssertTrue(session.downloadManager.items.isEmpty, "遮断時はダウンロード項目を作らない")

    // 対の確かめ: カードを閉じて裏ページへ戻れば同じ <a download> が完了する。
    var completed = false
    session.downloadManager.onDownloadCompleted = { _ in completed = true }
    session.goBack()
    XCTAssertNil(session.activeHandoffState)
    XCTAssertEqual(runtime.canStartDownload?(), true)
    runtime.webView.evaluateJavaScript("document.getElementById('dl').click();")
    pumpMain(until: { completed }, timeout: 5, "カード閉鎖後は同じ <a download> が完了する")
    XCTAssertEqual(session.downloadManager.items.first?.filename, "secret.txt")
  }

  /// `canAutoOpenExternalURL` が偽のときは能動遷移・リダイレクトとも外部ブラウザを起動せず受動待機カードへ留め、
  /// `deleteProfile` による同一 `tab.id` 移管でも一時バイパスとランタイムを消去する。
  func testHandoffAutoOpenGateAndDeleteProfileClearsBypass() throws {
    let extServer = try LocalLoopbackHTTPServer(routes: [
      "/ext": "<!doctype html><title>Ext</title><p>ext</p>"
    ])
    defer { extServer.stop() }
    let extURL = URL(string: "http://localhost:\(extServer.port)/ext")!
    let originServer = try LocalLoopbackHTTPServer(responses: [
      "/home": .html("<!doctype html><title>Home</title><p>home</p>"),
      "/jump": .redirect(extURL.absoluteString),
    ])
    defer { originServer.stop() }

    let store = BrowserStore.inMemory(language: .ja)
    let fake = BrowserToolsServicesFake()
    let session = BrowserSession(store: store, services: fake)
    defer { session.stop(flushingActiveTab: false) }
    session.start(initialWorkspaceId: UUID(), workspaceName: "orbe")
    session.setBrowserOpen(true)
    XCTAssertTrue(session.setExternalHandoffHost("localhost", enabled: true))

    // 1. canAutoOpenExternalURL == false: 明示 load と WebKit 302 の双方で無断外部起動せず受動待機カードになる。
    var allowAutoOpen = false
    session.canAutoOpenExternalURL = { _ in allowAutoOpen }
    XCTAssertTrue(session.load(extURL))
    XCTAssertTrue(fake.openedExternalURLs.isEmpty, "自動起動禁止時は load で外部ブラウザを起動しない")
    XCTAssertEqual(session.activeHandoffState?.openedExternally, false)
    XCTAssertEqual(session.activeHandoffState?.isPendingBackgroundRedirect, false)

    var finishes = 0
    session.onActiveNavigationFinish = { finishes += 1 }
    XCTAssertTrue(session.load(originServer.url(for: "/home")))
    pumpMain(until: { finishes >= 1 }, timeout: 5, "元ページ読込完了")
    let runtime = try XCTUnwrap(session.activeRuntime)
    runtime.load(originServer.url(for: "/jump"))
    pumpMain(until: { session.activeHandoffState != nil }, timeout: 5, "302 リダイレクトで受動待機カード表示")
    XCTAssertTrue(fake.openedExternalURLs.isEmpty, "自動起動禁止時は 302 で外部ブラウザを起動しない")
    XCTAssertEqual(session.activeHandoffState?.openedExternally, false)
    XCTAssertEqual(session.activeHandoffState?.isPendingBackgroundRedirect, false)

    // 2. deleteProfile で同一 tab.id のまま付け替えられたタブの一時バイパスが消去され受動待機へ戻る。
    allowAutoOpen = true
    try assertDeleteProfileClearsTabBypass(
      session: session, store: store, fake: fake, extURL: extURL, finishes: { finishes })
  }

  private func assertDeleteProfileClearsTabBypass(
    session: BrowserSession, store: BrowserStore, fake: BrowserToolsServicesFake,
    extURL: URL, finishes: () -> Int
  ) throws {
    let customProfile = try XCTUnwrap(
      store.createProfile(name: "Temp", color: .teal, mcpAllowed: true).value)
    let fallbackProfile = try XCTUnwrap(store.profiles.first { $0.id != customProfile.id })
    let space = try XCTUnwrap(store.activeSpace)
    XCTAssertTrue(session.setSpaceProfile(space.id, profileId: customProfile.id))
    let tab = try XCTUnwrap(session.openTab(url: nil, activate: true))

    XCTAssertTrue(session.load(extURL))
    XCTAssertEqual(session.activeHandoffState?.openedExternally, true)
    let beforeBypass = finishes()
    XCTAssertTrue(session.openActiveHandoffInApp())
    pumpMain(until: { finishes() > beforeBypass }, timeout: 5, "バイパスタブ読込完了")
    XCTAssertNotNil(session.runtimes[tab.id])

    let extCountBefore = fake.openedExternalURLs.count
    XCTAssertTrue(session.deleteProfile(customProfile.id, reassigningTo: fallbackProfile.id))
    XCTAssertEqual(store.activeTab?.id, tab.id, "同一 tab.id のまま付け替え先プロファイルへ移管される")
    XCTAssertNil(session.runtimes[tab.id], "deleteProfile で旧ランタイムを破棄する")
    XCTAssertEqual(
      session.activeHandoffState?.openedExternally, false,
      "deleteProfile で一時バイパスが消去され受動待機カードへ再評価される")
    XCTAssertEqual(fake.openedExternalURLs.count, extCountBefore, "deleteProfile 再評価で無断起動しない")

    XCTAssertTrue(session.load(extURL))
    XCTAssertEqual(session.activeHandoffState?.openedExternally, true, "再能動遷移で自動転送へ戻る")
    XCTAssertEqual(fake.openedExternalURLs.count, extCountBefore + 1)
  }

  /// 未コミットランタイム切り離しの 2 段階解放契約（UI アンマウント後に `invalidate()`）、
  /// 確定済み裏ページの進行中サブリソース読み込み保全、および裏ページあり離脱後の無損失復帰を守る。
  func testHandoffTwoPhaseUncommittedReleaseAndUnderlyingPreservation() throws {
    let hangServer = try HangingLoopbackServer()
    defer { hangServer.stop() }
    let extURL = URL(string: "https://www.netflix.com/watch/42")!
    let originServer = try LocalLoopbackHTTPServer(responses: [
      "/home": .html("<!doctype html><title>Home</title><p>ok</p>"),
      "/jump": .redirect(extURL.absoluteString),
    ])
    defer { originServer.stop() }

    let store = BrowserStore.inMemory(language: .ja)
    let fake = BrowserToolsServicesFake()
    let session = BrowserSession(store: store, services: fake)
    defer { session.stop(flushingActiveTab: false) }
    session.start(initialWorkspaceId: UUID(), workspaceName: "orbe")
    session.setBrowserOpen(true)
    XCTAssertTrue(session.setExternalHandoffHost("www.netflix.com", enabled: true))

    // 1. 未コミットタブ 302 離脱の 2 段階解放: onActiveDisplayChange 中はまだ未解放、終了後に解放済み。
    let freshTab = try XCTUnwrap(session.openTab(url: nil, activate: true))
    XCTAssertTrue(session.load(originServer.url(for: "/jump")))
    pumpMain(until: { session.activeHandoffState != nil }, timeout: 5, "未コミット 302 捕捉")
    let uncommittedRuntime = try XCTUnwrap(session.runtimes[freshTab.id])
    XCTAssertNil(uncommittedRuntime.committedPage)

    var delegateAliveDuringDisplayCallback: Bool?
    session.onActiveDisplayChange = { _, _ in
      if delegateAliveDuringDisplayCallback == nil {
        delegateAliveDuringDisplayCallback = uncommittedRuntime.webView.navigationDelegate != nil
      }
    }
    let secondTab = try XCTUnwrap(session.openTab(url: nil, activate: true))
    session.onActiveDisplayChange = nil
    XCTAssertEqual(
      delegateAliveDuringDisplayCallback, true,
      "UI アンマウント通知中は未コミットランタイムがまだ invalidate されない")
    XCTAssertNil(
      uncommittedRuntime.webView.navigationDelegate,
      "タブ切替完了後（defer）に未コミットランタイムが invalidate される")
    XCTAssertNil(session.runtimes[freshTab.id])

    // 2. 確定済み裏ページの進行中 fetch をカード出現で中断せず、タブ離脱・閉鎖→再開放でも無損失維持する。
    try assertUnderlyingSubresourceAndLosslessReturn(
      session: session, originURL: originServer.url(for: "/home"),
      hangServer: hangServer, extURL: extURL, spareTabId: secondTab.id)
  }

  private func assertUnderlyingSubresourceAndLosslessReturn(
    session: BrowserSession, originURL: URL, hangServer: HangingLoopbackServer, extURL: URL,
    spareTabId: UUID
  ) throws {
    var finishes = 0
    session.onActiveNavigationFinish = { finishes += 1 }
    let homeTab = try XCTUnwrap(session.openTab(url: nil, activate: true))
    XCTAssertTrue(session.load(originURL))
    pumpMain(until: { finishes >= 1 }, timeout: 5, "確定済み裏ページ読込完了")
    let runtime = try XCTUnwrap(session.activeRuntime)

    // 遅延サブリソース読み込みとページ内マーカーを設定し、サーバー接続到達を確認してからカードを表示する。
    let script = """
      (() => {
        window.__marker = 'alive';
        window.__aborted = false;
        fetch('http://127.0.0.1:\(hangServer.port)/slow', { mode: 'no-cors' })
          .catch(() => { window.__aborted = true; });
        return 'started';
      })()
      """
    XCTAssertEqual(try evalJSString(script, in: runtime.webView), "started")
    pumpMain(
      until: { hangServer.acceptedCount >= 1 }, timeout: 5,
      "前提: 進行中 fetch が HangingLoopbackServer へ接続到達している")

    XCTAssertTrue(session.load(extURL))
    XCTAssertEqual(session.activeHandoffState?.hasUnderlyingPage, true)
    XCTAssertTrue(
      holds(for: 0.2) {
        (try? self.evalJSString("String(window.__aborted)", in: runtime.webView)) == "false"
      },
      "確定済み裏ページへの案内カード表示で進行中サブリソースを stopLoading しない")

    // タブ離脱およびブラウザ閉鎖→再開放でカードだけ消え、同一 WKWebView と JS 状態が無損失で残る。
    XCTAssertTrue(session.selectTab(spareTabId))
    XCTAssertTrue(session.selectTab(homeTab.id))
    XCTAssertNil(session.activeHandoffState)
    XCTAssertTrue(session.runtimes[homeTab.id] === runtime, "タブ離脱後も同一ランタイムを保持")
    XCTAssertEqual(try evalJSString("window.__marker", in: runtime.webView), "alive")

    XCTAssertTrue(session.load(extURL))
    session.setBrowserOpen(false)
    session.setBrowserOpen(true)
    XCTAssertNil(session.activeHandoffState, "裏ページありカード閉鎖→再開放後は元ページへ戻る")
    XCTAssertTrue(session.runtimes[homeTab.id] === runtime, "閉鎖→再開放後も同一ランタイムを保持")
    XCTAssertEqual(try evalJSString("window.__marker", in: runtime.webView), "alive")

    // 対の確かめ: stopLoading() を実行すると接続中のサブリソース fetch が中断されて __aborted === true になる。
    runtime.webView.stopLoading()
    pumpMain(
      until: {
        (try? self.evalJSString("String(window.__aborted)", in: runtime.webView)) == "true"
      }, timeout: 5, "対の確かめ: stopLoading() で進行中 fetch が中断される")
  }

  /// クロスオリジンおよび不透明オリジン（`sandbox`）iframe からの `window.top.location` 遷移で
  /// 外部ブラウザを自動起動せず受動待機カードへ留め、同一オリジン iframe からは自動起動することを守る。
  func testCrossOriginAndSandboxIframeTopLocationHandoffStaysPassive() throws {
    let extURL = URL(string: "https://www.netflix.com/watch/iframe-top")!
    let (mainServer, crossServer) = try makeTopLocationHandoffServers(extURL: extURL)
    defer {
      mainServer.stop()
      crossServer.stop()
    }

    let store = BrowserStore.inMemory(language: .ja)
    let fake = BrowserToolsServicesFake()
    let session = BrowserSession(store: store, services: fake)
    defer { session.stop(flushingActiveTab: false) }
    session.start(initialWorkspaceId: UUID(), workspaceName: "orbe")
    session.setBrowserOpen(true)
    session.canAutoOpenExternalURL = { _ in true }
    XCTAssertTrue(session.setExternalHandoffHost("www.netflix.com", enabled: true))

    var finishes = 0
    session.onActiveNavigationFinish = { finishes += 1 }
    _ = try XCTUnwrap(session.openTab(url: nil, activate: true))
    XCTAssertTrue(session.load(mainServer.url(for: "/main")))
    pumpMain(until: { finishes >= 1 }, timeout: 5, "メインページと iframe 読込完了")
    let runtime = try XCTUnwrap(session.activeRuntime)

    for (frameId, label) in [("cross", "クロスオリジン"), ("opaque", "不透明 sandbox")] {
      _ = try evalJSString(
        "document.getElementById('\(frameId)').contentWindow.postMessage('go', '*'); 'sent'",
        in: runtime.webView)
      pumpMain(until: { session.activeHandoffState != nil }, timeout: 5, "\(label) top 遷移捕捉")
      XCTAssertEqual(session.activeHandoffState?.openedExternally, false, "\(label) は受動待機カードに留める")
      XCTAssertEqual(session.activeHandoffState?.hasUnderlyingPage, true)
      XCTAssertTrue(fake.openedExternalURLs.isEmpty, "\(label) iframe から外部ブラウザを自動起動しない")
      XCTAssertTrue(session.dismissActiveHandoffCard())
    }

    // 対照: 同一オリジン iframe からの top 遷移は通常通り自動起動する。
    _ = try evalJSString(
      "document.getElementById('same').contentWindow.postMessage('go', '*'); 'sent'",
      in: runtime.webView)
    pumpMain(until: { session.activeHandoffState != nil }, timeout: 5, "同一オリジン iframe top 遷移捕捉")
    XCTAssertEqual(session.activeHandoffState?.openedExternally, true)
    XCTAssertEqual(fake.openedExternalURLs, [extURL])
  }

  /// 閲覧中ドメインを外部転送 ON にした直後の `<a download>` が外部転送へ捕捉されダウンロードされないこと、
  /// および `<a download>` 開始後の 302 リダイレクト先が外部転送対象ホスト／非 HTTP スキームのとき
  /// `.cancelled` 遮断（失敗トースト・案内カード・外部起動なし）となることを守る。
  func testAnchorDownloadRespectsExternalHandoffAndDownloadRedirectPolicyCancelsSilently() throws {
    let extServer = try LocalLoopbackHTTPServer(responses: [
      "/secret.bin": .response(
        status: "200 OK", contentType: "application/octet-stream",
        headers: [("Content-Disposition", "attachment; filename=\"secret.bin\"")],
        body: Data("ext-secret".utf8))
    ])
    defer { extServer.stop() }
    let extDownloadURL = URL(string: "http://localhost:\(extServer.port)/secret.bin")!

    let pageHTML = """
      <!doctype html><title>Origin</title><body>
        <a id='same-dl' href='/export.csv' download='export.csv'>same</a>
      </body>
      """
    let originServer = try LocalLoopbackHTTPServer(responses: [
      "/page": .html(pageHTML),
      "/export.csv": .response(
        status: "200 OK", contentType: "text/csv; charset=utf-8", body: Data("a,b\n1,2\n".utf8)),
      "/redir-ext": .response(
        status: "302 Found", contentType: "text/plain",
        headers: [
          ("Location", extDownloadURL.absoluteString),
          ("Content-Disposition", "attachment; filename=\"redir-ext.bin\""),
        ],
        body: Data()),
      "/redir-scheme": .redirect("orbe-blocked://launch/file.bin"),
      "/redir-ok": .redirect("/final.txt"),
      "/final.txt": .response(
        status: "200 OK", contentType: "text/plain; charset=utf-8", body: Data("redir-ok".utf8)),
    ])
    defer { originServer.stop() }

    let store = BrowserStore.inMemory(language: .ja)
    let fake = BrowserToolsServicesFake()
    let session = BrowserSession(store: store, services: fake)
    defer { session.stop(flushingActiveTab: false) }
    session.start(initialWorkspaceId: UUID(), workspaceName: "orbe")
    session.setBrowserOpen(true)

    var finishes = 0
    session.onActiveNavigationFinish = { finishes += 1 }
    XCTAssertTrue(session.load(originServer.url(for: "/page")))
    pumpMain(until: { finishes >= 1 }, timeout: 5, "元ページ読込完了")
    let runtime = try XCTUnwrap(session.activeRuntime)

    var failedItems: [BrowserDownloadItem] = []
    var completedItems: [BrowserDownloadItem] = []
    session.downloadManager.onDownloadFailed = { failedItems.append($0) }
    session.downloadManager.onDownloadCompleted = { completedItems.append($0) }

    // 1. 対照: 通常 HTTP 同一ホストへの 302 リダイレクトダウンロードは許可され完了する。
    var startedAllowedDownload = false
    runtime.webView.startDownload(using: URLRequest(url: originServer.url(for: "/redir-ok"))) {
      download in
      MainActor.assumeIsolated {
        startedAllowedDownload = true
        runtime.onDownloadRequested?(download, "redir-ok.bin")
      }
    }
    pumpMain(
      until: { startedAllowedDownload && completedItems.contains { $0.filename == "final.txt" } },
      timeout: 8, "許可された通常 HTTP リダイレクトダウンロードは完了する")
    let completedAllowed = try XCTUnwrap(completedItems.first { $0.filename == "final.txt" })
    XCTAssertEqual(
      try Data(contentsOf: XCTUnwrap(completedAllowed.destinationURL)), Data("redir-ok".utf8))

    // 2. 外部転送対象ホスト（localhost）へのダウンロード 302 リダイレクトは willPerformHTTPRedirection で .cancelled 遮断。
    XCTAssertTrue(session.setExternalHandoffHost("localhost", enabled: true))
    var startedDownload = false
    runtime.webView.startDownload(using: URLRequest(url: originServer.url(for: "/redir-ext"))) {
      download in
      MainActor.assumeIsolated {
        startedDownload = true
        runtime.onDownloadRequested?(download, "redir-ext.bin")
      }
    }
    pumpMain(
      until: { startedDownload && session.downloadManager.items.first?.state == .cancelled },
      timeout: 8,
      "外部転送対象ホストへのダウンロード 302 リダイレクトが .cancelled で遮断される")
    XCTAssertTrue(
      holds(for: 0.15) {
        failedItems.isEmpty && session.activeHandoffState == nil && fake.openedExternalURLs.isEmpty
      }, "リダイレクトポリシー遮断時は失敗通知・案内カード・外部起動のいずれも発火しない")

    // 3. 非 HTTP スキームへの 302 リダイレクトも willPerformHTTPRedirection で .cancelled 遮断される。
    let itemsBeforeScheme = session.downloadManager.items.count
    var startedSchemeDownload = false
    runtime.webView.startDownload(using: URLRequest(url: originServer.url(for: "/redir-scheme"))) {
      download in
      MainActor.assumeIsolated {
        startedSchemeDownload = true
        runtime.onDownloadRequested?(download, "redir-scheme.bin")
      }
    }
    pumpMain(
      until: {
        startedSchemeDownload && session.downloadManager.items.count > itemsBeforeScheme
          && session.downloadManager.items.first?.state == .cancelled
      }, timeout: 8, "非 HTTP スキームへのダウンロード 302 リダイレクトが .cancelled で遮断される")
    XCTAssertTrue(failedItems.isEmpty)

    // 4. ポリシー遮断直後でも外部転送 OFF の通常 <a download> は阻害されず完了する。
    runtime.webView.evaluateJavaScript("document.getElementById('same-dl').click();")
    pumpMain(
      until: { completedItems.contains { $0.filename == "export.csv" } }, timeout: 8,
      "ポリシー遮断直後の通常 <a download> も正常完了する")

    // 5. 閲覧中ホスト（127.0.0.1）を外部転送 ON にした直後の <a download> は外部転送へ回る。
    XCTAssertTrue(session.setExternalHandoffHost("127.0.0.1", enabled: true))
    let itemsBeforeAnchor = session.downloadManager.items.count
    runtime.webView.evaluateJavaScript("document.getElementById('same-dl').click();")
    pumpMain(
      until: { session.activeHandoffState?.url == originServer.url(for: "/export.csv") }, timeout: 5,
      "外部転送 ON のホスト上の <a download> が外部転送案内カードへ捕捉される")
    XCTAssertEqual(fake.openedExternalURLs, [originServer.url(for: "/export.csv")])
    XCTAssertEqual(
      session.downloadManager.items.count, itemsBeforeAnchor,
      "外部転送捕捉時はダウンロード項目を作らない")
  }

  /// 未到達タブの明示外部転送で既存未コミットランタイムが即座に 2 段階解放されること、
  /// および案内カード表示中に裏ランタイムへ遅延 `didCommit` が入っても `hasUnderlyingPage == false` なら
  /// 再外部転送・タブ離脱の双方で確実に切り離し解放されることを守る。
  func testUncommittedHandoffExplicitLoadTwoPhaseReleasesAndDelayedCommitStillDetaches() throws {
    let server = try LocalLoopbackHTTPServer(responses: [
      "/hang": .hang,
      "/home": .html("<!doctype html><title>Home</title><p>ok</p>"),
      "/jump": .redirect("https://www.netflix.com/watch/101"),
    ])
    defer { server.stop() }
    let extURL1 = URL(string: "https://www.netflix.com/watch/101")!
    let extURL2 = URL(string: "https://www.netflix.com/watch/202")!

    let store = BrowserStore.inMemory(language: .ja)
    let fake = BrowserToolsServicesFake()
    let session = BrowserSession(store: store, services: fake)
    defer { session.stop(flushingActiveTab: false) }
    session.start(initialWorkspaceId: UUID(), workspaceName: "orbe")
    session.setBrowserOpen(true)
    XCTAssertTrue(session.setExternalHandoffHost("www.netflix.com", enabled: true))

    // 1. 未到達タブが暫定遷移中に明示外部転送（⌘L）→ UI アンマウント通知後に即座に 2 段階解放される。
    let tab1 = try XCTUnwrap(session.openTab(url: nil, activate: true))
    XCTAssertTrue(session.load(server.url(for: "/hang")))
    let runtime1 = try XCTUnwrap(session.runtimes[tab1.id])
    XCTAssertNil(runtime1.committedPage)

    var callbackSawNilRuntime = false
    var delegateAliveInCallback = false
    session.onActiveDisplayChange = { displayed, _ in
      callbackSawNilRuntime = displayed == nil
      delegateAliveInCallback = runtime1.webView.navigationDelegate != nil
    }
    XCTAssertTrue(session.load(extURL1))
    session.onActiveDisplayChange = nil
    XCTAssertTrue(callbackSawNilRuntime, "未到達ランタイムの即時解放では UI へ nil を渡す")
    XCTAssertTrue(delegateAliveInCallback, "UI 通知中はまだ invalidate されない")
    XCTAssertNil(runtime1.webView.navigationDelegate, "UI 通知直後に invalidate される")
    XCTAssertNil(session.runtimes[tab1.id])
    XCTAssertEqual(session.activeHandoffState?.hasUnderlyingPage, false)

    // 2. 302 捕捉で未到達カード（hasUnderlyingPage == false）表示中に裏ランタイムへ遅延コミットが混入しても、
    //    再外部転送では hasUnderlyingPage == false を維持して即 2 段階解放し、タブ離脱でも必ず切り離す。
    let tab2 = try XCTUnwrap(session.openTab(url: nil, activate: true))
    XCTAssertTrue(session.load(server.url(for: "/jump")))
    pumpMain(until: { session.activeHandoffState?.url == extURL1 }, timeout: 5, "302 捕捉カード表示")
    let runtime2 = try XCTUnwrap(session.runtimes[tab2.id])
    XCTAssertEqual(session.activeHandoffState?.hasUnderlyingPage, false)

    // 遅延 didCommit が到着して committedPage が設定された競合状態を再現する。
    runtime2.committedPage = BrowserTabRuntime.CommittedPage(
      url: server.url(for: "/home"), isLocalHTML: false)

    // 再外部転送しても hasUnderlyingPage == false が引き継がれ、runtime2 が即 2 段階解放される。
    XCTAssertTrue(session.load(extURL2))
    XCTAssertEqual(session.activeHandoffState?.hasUnderlyingPage, false)
    XCTAssertNil(session.runtimes[tab2.id], "遅延コミット済みでも hasUnderlyingPage == false なら切り離す")
    XCTAssertTrue(runtime2.isInvalidated)

    // 3. 同様に、タブ離脱経路（detachUncommittedRuntimeIfNeeded）でも遅延コミット済みランタイムを切り離し、
    //    次回復帰時はキャンセル済みページではなく DB 上の外部転送先に対する受動案内カードへ戻る。
    let tab3 = try XCTUnwrap(session.openTab(url: nil, activate: true))
    XCTAssertTrue(session.load(server.url(for: "/jump")))
    pumpMain(until: { session.activeHandoffState?.url == extURL1 }, timeout: 5, "tab3 302 捕捉")
    let runtime3 = try XCTUnwrap(session.runtimes[tab3.id])
    runtime3.committedPage = BrowserTabRuntime.CommittedPage(
      url: server.url(for: "/home"), isLocalHTML: false)
    _ = try XCTUnwrap(session.openTab(url: nil, activate: true))
    XCTAssertNil(session.runtimes[tab3.id], "タブ離脱時に hasUnderlyingPage == false なら必ず切り離す")
    XCTAssertTrue(runtime3.isInvalidated)
    session.selectTab(tab3.id)
    XCTAssertNil(session.runtimes[tab3.id], "受動案内カード復帰時に裏ランタイムは再生成されない")
    XCTAssertEqual(session.activeHandoffState?.url, extURL1)
    XCTAssertEqual(session.activeHandoffState?.openedExternally, false)
    XCTAssertEqual(session.activeHandoffState?.hasUnderlyingPage, false)
  }

  private func makeTopLocationHandoffServers(
    extURL: URL
  ) throws -> (LocalLoopbackHTTPServer, LocalLoopbackHTTPServer) {
    let jumpHTML = """
      <!doctype html><body><script>
        window.addEventListener('message', (e) => {
          if (e.data === 'go') window.top.location = '\(extURL.absoluteString)';
        });
      </script></body>
      """
    let crossServer = try LocalLoopbackHTTPServer(responses: ["/cross": .html(jumpHTML)])
    let crossOrigin = "http://127.0.0.1:\(crossServer.port)"
    let mainServer = try LocalLoopbackHTTPServer(responses: [
      "/main": .html(
        """
        <!doctype html><body>
          <iframe id='cross' sandbox='allow-scripts allow-top-navigation allow-same-origin'
            src='\(crossOrigin)/cross'></iframe>
          <iframe id='opaque' sandbox='allow-scripts allow-top-navigation'
            src='/same'></iframe>
          <iframe id='same' src='/same'></iframe>
        </body>
        """),
      "/same": .html(jumpHTML),
    ])
    return (mainServer, crossServer)
  }
}
