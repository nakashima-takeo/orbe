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
    try assertUnstartedStopLoadingRestoresPendingState(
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

    let afterStopURL = server.url(for: "/base-after-stop")
    stopRuntime.webView.evaluateJavaScript(
      "history.pushState({}, '', '/base-after-stop'); document.title = 'AfterStop';")
    pumpMain(
      until: { stopRuntime.committedURL == afterStopURL && stopRuntime.title == "AfterStop" },
      timeout: 5, "未開始窓 stopLoading() 後も pushState とタイトル同期が継続する")
  }
}
