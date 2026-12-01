import Foundation
import OrbeTestSupport
import WebKit
import XCTest

@testable import Orbe

/// ダウンロード判定（`navigationAction`・`navigationResponse`・`didBecome`）を `BrowserTabRuntime` へ転送しつつ
/// 下されたポリシーを記録するイベント駆動スパイ。
@MainActor
private final class HandoffDownloadPolicySpy: NSObject, WKNavigationDelegate {
  weak var target: BrowserTabRuntime?
  var actionDecisions: [(url: URL?, policy: WKNavigationActionPolicy)] = []
  var responseDecisions: [(url: URL?, policy: WKNavigationResponsePolicy)] = []

  init(target: BrowserTabRuntime) {
    self.target = target
  }

  func webView(
    _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
    decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
  ) {
    let url = navigationAction.request.url
    guard let target else {
      decisionHandler(.cancel)
      return
    }
    target.webView(webView, decidePolicyFor: navigationAction) { policy in
      self.actionDecisions.append((url: url, policy: policy))
      decisionHandler(policy)
    }
  }

  func webView(
    _ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
    decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void
  ) {
    let url = navigationResponse.response.url
    guard let target else {
      decisionHandler(.cancel)
      return
    }
    target.webView(webView, decidePolicyFor: navigationResponse) { policy in
      self.responseDecisions.append((url: url, policy: policy))
      decisionHandler(policy)
    }
  }

  func webView(
    _ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload
  ) {
    target?.webView(webView, navigationAction: navigationAction, didBecome: download)
  }

  func webView(
    _ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload
  ) {
    target?.webView(webView, navigationResponse: navigationResponse, didBecome: download)
  }

  func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
    target?.webView(webView, didCommit: navigation)
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    target?.webView(webView, didFinish: navigation)
  }
}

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
    let spy = HandoffDownloadPolicySpy(target: runtime)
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
    session.canAutoOpenExternalURL = { allowAutoOpen }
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
    session.onActiveDisplayChange = { _ in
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
      hangPort: hangServer.port, extURL: extURL, spareTabId: secondTab.id)
  }

  private func assertUnderlyingSubresourceAndLosslessReturn(
    session: BrowserSession, originURL: URL, hangPort: UInt16, extURL: URL, spareTabId: UUID
  ) throws {
    var finishes = 0
    session.onActiveNavigationFinish = { finishes += 1 }
    let homeTab = try XCTUnwrap(session.openTab(url: nil, activate: true))
    XCTAssertTrue(session.load(originURL))
    pumpMain(until: { finishes >= 1 }, timeout: 5, "確定済み裏ページ読込完了")
    let runtime = try XCTUnwrap(session.activeRuntime)

    // 遅延サブリソース読み込みとページ内マーカーを設定してから外部転送カードを表示する。
    let script = """
      window.__marker = 'alive';
      window.__aborted = false;
      fetch('http://127.0.0.1:\(hangPort)/slow', { mode: 'no-cors' })
        .catch(() => { window.__aborted = true; });
      """
    runtime.webView.evaluateJavaScript(script)
    nextTurn()

    XCTAssertTrue(session.load(extURL))
    XCTAssertEqual(session.activeHandoffState?.hasUnderlyingPage, true)
    XCTAssertTrue(
      holds(for: 0.2) { self.evalBool("window.__aborted === true", in: runtime.webView) == false },
      "確定済み裏ページへの案内カード表示で進行中サブリソースを stopLoading しない")

    // タブ離脱およびブラウザ閉鎖→再開放でカードだけ消え、同一 WKWebView と JS 状態が無損失で残る。
    XCTAssertTrue(session.selectTab(spareTabId))
    XCTAssertTrue(session.selectTab(homeTab.id))
    XCTAssertNil(session.activeHandoffState)
    XCTAssertTrue(session.runtimes[homeTab.id] === runtime, "タブ離脱後も同一ランタイムを保持")
    XCTAssertEqual(evalString("window.__marker", in: runtime.webView), "alive")

    XCTAssertTrue(session.load(extURL))
    session.setBrowserOpen(false)
    session.setBrowserOpen(true)
    XCTAssertNil(session.activeHandoffState, "裏ページありカード閉鎖→再開放後は元ページへ戻る")
    XCTAssertTrue(session.runtimes[homeTab.id] === runtime, "閉鎖→再開放後も同一ランタイムを保持")
    XCTAssertEqual(evalString("window.__marker", in: runtime.webView), "alive")
  }

  private func evalBool(_ expr: String, in webView: WKWebView) -> Bool {
    var result = false
    var done = false
    webView.evaluateJavaScript(expr) { value, _ in
      result = (value as? Bool) ?? false
      done = true
    }
    _ = waitUntil(2) { done }
    return result
  }

  private func evalString(_ expr: String, in webView: WKWebView) -> String? {
    var result: String?
    var done = false
    webView.evaluateJavaScript(expr) { value, _ in
      result = value as? String
      done = true
    }
    _ = waitUntil(2) { done }
    return result
  }
}
