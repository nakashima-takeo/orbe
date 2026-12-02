import Foundation
import OrbeTestSupport
import WebKit
import XCTest

@testable import Orbe

/// コミット済み応答ダウンロード変換・`<a download>` の暫定遷移隔離・未開始窓 `stopLoading()` の回帰テスト。
extension BrowserDownloadTests {
  /// `<a download>` が無関係な進行中暫定遷移を汚染しないこと、コミット済みページ上の応答ダウンロードで
  /// `didFailProvisionalNavigation` 非到達時も遷移状態が復帰すること、および未開始窓 `stopLoading()` の復帰を守る。
  func testAnchorDownloadIsolationCommittedDownloadConversionAndUnstartedStopLoading() throws {
    let pageHTML = """
      <!doctype html><title>Base</title><body>
        <a id='anchor-dl' href='/anchor-payload' download='anchor.txt'>dl</a>
      </body>
      """
    let server = try LocalLoopbackHTTPServer(responses: [
      "/base": .html(pageHTML),
      "/anchor-payload": .response(
        status: "200 OK", contentType: "text/plain; charset=utf-8", body: Data("anchor-ok".utf8)),
      "/dl": .response(
        status: "200 OK", contentType: "application/octet-stream",
        headers: [("Content-Disposition", "attachment; filename=\"committed.bin\"")],
        body: Data("committed-dl".utf8)),
      "/redir-dl": .redirect("/actual.bin"),
      "/actual.bin": .response(
        status: "200 OK", contentType: "application/octet-stream",
        headers: [("Content-Disposition", "attachment; filename=\"actual.bin\"")],
        body: Data("redir-dl".utf8)),
      "/hang": .hang,
    ])
    defer { server.stop() }

    let store = BrowserStore.inMemory(language: .ja)
    let session = BrowserSession(store: store)
    session.start(initialWorkspaceId: UUID())
    session.setBrowserOpen(true)
    defer { session.stop(flushingActiveTab: false) }

    var completed: [BrowserDownloadItem] = []
    session.downloadManager.onDownloadCompleted = { completed.append($0) }

    let baseURL = server.url(for: "/base")
    try assertCommittedConversionAndAnchorIsolation(
      session: session, server: server, baseURL: baseURL, completedCount: { completed.count })
    try assertRedirectedResponseDownloadMatchesLatestURL(
      session: session, server: server, baseURL: baseURL, completedCount: { completed.count })
    try assertUnstartedStopLoadingRestoresPendingState(
      session: session, server: server, baseURL: baseURL)
    try assertInvalidatedRuntimeCancelsDeferredActionAndResponsePolicies(
      session: session, server: server, baseURL: baseURL)
  }

  private func assertCommittedConversionAndAnchorIsolation(
    session: BrowserSession, server: LocalLoopbackHTTPServer, baseURL: URL,
    completedCount: () -> Int
  ) throws {
    let tab = try XCTUnwrap(session.openTab(url: nil, activate: true))
    XCTAssertTrue(session.load(baseURL))
    let runtime = try XCTUnwrap(session.runtimes[tab.id])
    pumpMain(
      until: { runtime.committedURL == baseURL && !runtime.isLoading }, timeout: 6,
      "ベースページ読込完了")

    let proxy = DownloadConversionRaceProxy(target: runtime)
    proxy.suppressFailProvisional = true
    runtime.webView.navigationDelegate = proxy
    defer {
      withExtendedLifetime(proxy) {}
      if !runtime.isInvalidated { runtime.webView.navigationDelegate = runtime }
    }

    let beforeCommittedDL = completedCount()
    XCTAssertTrue(session.load(server.url(for: "/dl")))
    pumpMain(
      until: { completedCount() == beforeCommittedDL + 1 }, timeout: 8,
      "コミット済みページ上の応答ダウンロード完了")
    XCTAssertFalse(
      runtime.isProvisionalNavigation,
      "didFailProvisional 非到達でも didBecome: で pendingNavigation が解放される")
    XCTAssertEqual(runtime.lastRequestedURL, baseURL)

    let pushedURL = server.url(for: "/base-pushed")
    runtime.webView.evaluateJavaScript(
      "history.pushState({}, '', '/base-pushed'); document.title = 'BasePushed';")
    pumpMain(
      until: { runtime.committedURL == pushedURL && runtime.title == "BasePushed" }, timeout: 5,
      "応答ダウンロード復帰後も pushState とタイトル同期が継続する")

    XCTAssertTrue(session.load(server.url(for: "/hang")))
    pumpMain(
      until: { runtime.pendingNavigation?.didStartProvisional == true }, timeout: 5,
      "/hang の暫定遷移開始")
    let hangPendingNav = try XCTUnwrap(runtime.pendingNavigation?.navigation)
    let beforeAnchorDL = completedCount()
    runtime.webView.evaluateJavaScript("document.getElementById('anchor-dl').click();")
    pumpMain(
      until: { completedCount() == beforeAnchorDL + 1 }, timeout: 8,
      "暫定遷移中の <a download> が完了する")
    XCTAssertTrue(
      runtime.pendingNavigation?.matches(hangPendingNav) == true,
      "<a download> の decidePolicyFor / didBecome: が進行中 pendingNavigation を解放しない")
    XCTAssertNil(
      runtime.pendingNavigation?.convertedDownloadURL,
      "<a download> が進行中 pendingNavigation へ convertedDownloadURL を誤設定しない")
  }

  private func assertUnstartedStopLoadingRestoresPendingState(
    session: BrowserSession, server: LocalLoopbackHTTPServer, baseURL: URL
  ) throws {
    let stopTab = try XCTUnwrap(session.openTab(url: nil, activate: true))
    XCTAssertTrue(session.load(baseURL))
    let stopRuntime = try XCTUnwrap(session.runtimes[stopTab.id])
    pumpMain(
      until: { stopRuntime.committedURL == baseURL && !stopRuntime.isLoading }, timeout: 6,
      "stopLoading 検証用ページ読込完了")
    let spy = BrowserNavigationPolicySpy(target: stopRuntime)
    var deferredProceed: (@MainActor () -> Void)?
    let nextHangURL = server.url(for: "/hang?unstarted=1")
    spy.deferDecision = { action, proceed in
      guard action.request.url == nextHangURL else { return false }
      deferredProceed = proceed
      return true
    }
    stopRuntime.webView.navigationDelegate = spy
    defer {
      withExtendedLifetime(spy) {}
      if !stopRuntime.isInvalidated { stopRuntime.webView.navigationDelegate = stopRuntime }
    }
    XCTAssertTrue(session.load(nextHangURL))
    pumpMain(until: { deferredProceed != nil }, timeout: 5, "未開始窓でアクション判定を保留")
    XCTAssertEqual(stopRuntime.pendingNavigation?.didStartProvisional, false)
    stopRuntime.stopLoading()
    XCTAssertFalse(
      stopRuntime.isProvisionalNavigation,
      "未開始窓の stopLoading() で pendingNavigation が即時解放される")
    XCTAssertEqual(stopRuntime.lastRequestedURL, baseURL)
    spy.deferDecision = nil
    deferredProceed?()

    // session.reloadOrStop() 経路でも未開始窓の pendingNavigation が即時解放される。
    let nextHangURL2 = server.url(for: "/hang?unstarted=2")
    var deferredProceed2: (@MainActor () -> Void)?
    spy.deferDecision = { action, proceed in
      guard action.request.url == nextHangURL2 else { return false }
      deferredProceed2 = proceed
      return true
    }
    XCTAssertTrue(session.load(nextHangURL2))
    pumpMain(until: { deferredProceed2 != nil }, timeout: 5, "reloadOrStop 用の未開始窓保留")
    XCTAssertEqual(stopRuntime.pendingNavigation?.didStartProvisional, false)
    XCTAssertTrue(session.reloadOrStop(), "未開始窓でも reloadOrStop() が停止として受理される")
    XCTAssertFalse(stopRuntime.isProvisionalNavigation)
    XCTAssertEqual(stopRuntime.lastRequestedURL, baseURL)
    spy.deferDecision = nil
    deferredProceed2?()

    let afterStopURL = server.url(for: "/base-after-stop")
    stopRuntime.webView.evaluateJavaScript(
      "history.pushState({}, '', '/base-after-stop'); document.title = 'AfterStop';")
    pumpMain(
      until: { stopRuntime.committedURL == afterStopURL && stopRuntime.title == "AfterStop" },
      timeout: 5, "未開始窓 stopLoading() 後も pushState とタイトル同期が継続する")
  }

  /// 302 リダイレクト経由の応答ダウンロードで `navigationMetadata[nav].latestURL` と
  /// `responseURL` が一致し、空 `TODAY` タブ復帰とコミット済みページ遷移復帰の双方が完結することを守る。
  private func assertRedirectedResponseDownloadMatchesLatestURL(
    session: BrowserSession, server: LocalLoopbackHTTPServer, baseURL: URL,
    completedCount: () -> Int
  ) throws {
    let redirURL = server.url(for: "/redir-dl")

    // 1. 空 TODAY タブで 302 経由の応答ダウンロード → 空タブへ完全復帰。
    let emptyTab = try XCTUnwrap(session.openTab(url: nil, activate: true))
    let beforeEmpty = completedCount()
    XCTAssertTrue(session.load(redirURL))
    let emptyRuntime = try XCTUnwrap(session.runtimes[emptyTab.id])
    pumpMain(
      until: {
        completedCount() == beforeEmpty + 1 && session.runtimes[emptyTab.id] == nil
          && emptyRuntime.isInvalidated
      }, timeout: 8, "302 リダイレクト経由の空タブ初回 DL が空タブ復帰まで完走する")
    XCTAssertNil(session.store.tab(id: emptyTab.id)?.url)

    // 2. コミット済みページ + didFailProvisional 非到達でも 302 経由の DL 変換で遷移状態が解消する。
    let tab = try XCTUnwrap(session.openTab(url: nil, activate: true))
    XCTAssertTrue(session.load(baseURL))
    let runtime = try XCTUnwrap(session.runtimes[tab.id])
    pumpMain(
      until: { runtime.committedURL == baseURL && !runtime.isLoading }, timeout: 6,
      "302 DL 検証用ベースページ読込")
    let proxy = DownloadConversionRaceProxy(target: runtime)
    proxy.suppressFailProvisional = true
    runtime.webView.navigationDelegate = proxy
    defer {
      withExtendedLifetime(proxy) {}
      if !runtime.isInvalidated { runtime.webView.navigationDelegate = runtime }
    }
    let beforeCommitted = completedCount()
    XCTAssertTrue(session.load(redirURL))
    pumpMain(
      until: { completedCount() == beforeCommitted + 1 }, timeout: 8,
      "コミット済みページ上の 302 経由 DL 完了")
    XCTAssertFalse(
      runtime.isProvisionalNavigation,
      "302 リダイレクト先 URL でも latestURL 一致で pendingNavigation が解放される")
    XCTAssertEqual(runtime.lastRequestedURL, baseURL)
  }

  /// `WKNavigationAction` / `WKNavigationResponse` 判定の保留中に `runtime.invalidate()` が起きても、
  /// 解放時に双方とも `.cancel` を返して無効化後ランタイムへ遷移・ダウンロードを流入させないことを守る。
  private func assertInvalidatedRuntimeCancelsDeferredActionAndResponsePolicies(
    session: BrowserSession, server: LocalLoopbackHTTPServer, baseURL: URL
  ) throws {
    // 1. navigationAction 保留中に invalidate() → 解放時は .cancel。
    let tab1 = try XCTUnwrap(session.openTab(url: nil, activate: true))
    let runtime1 = try XCTUnwrap(session.ensureRuntime(for: tab1))
    let spy1 = BrowserNavigationPolicySpy(target: runtime1)
    var deferredAction: (@MainActor () -> Void)?
    spy1.deferDecision = { _, proceed in
      deferredAction = proceed
      return true
    }
    runtime1.webView.navigationDelegate = spy1
    defer { withExtendedLifetime(spy1) {} }
    runtime1.load(baseURL)
    pumpMain(until: { deferredAction != nil }, timeout: 5, "navigationAction 判定を保留")
    runtime1.invalidate()
    spy1.deferDecision = nil
    deferredAction?()
    XCTAssertEqual(spy1.actionDecisions.last?.policy, .cancel, "無効化後は action を .cancel で遮断")

    // 2. navigationResponse 保留中に invalidate() → 解放時は .cancel。
    let tab2 = try XCTUnwrap(session.openTab(url: nil, activate: true))
    let runtime2 = try XCTUnwrap(session.ensureRuntime(for: tab2))
    let spy2 = BrowserNavigationPolicySpy(target: runtime2)
    var deferredResponse: (@MainActor () -> Void)?
    spy2.deferResponseDecision = { _, proceed in
      deferredResponse = proceed
      return true
    }
    runtime2.webView.navigationDelegate = spy2
    defer { withExtendedLifetime(spy2) {} }
    runtime2.load(baseURL)
    pumpMain(until: { deferredResponse != nil }, timeout: 5, "navigationResponse 判定を保留")
    runtime2.invalidate()
    spy2.deferResponseDecision = nil
    deferredResponse?()
    XCTAssertEqual(
      spy2.responseDecisions.last?.policy, .cancel, "無効化後は response を .cancel で遮断")
  }
}
