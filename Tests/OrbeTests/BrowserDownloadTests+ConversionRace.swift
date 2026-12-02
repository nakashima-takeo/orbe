import Foundation
import OrbeTestSupport
import WebKit
import XCTest

@testable import Orbe

/// 未到達タブのダウンロード切替における IPC 順序競合（`didFailProvisionalNavigation(102)` 先着・
/// `didFailProvisionalNavigation` 非到達・非 102 エラー時の即時解放・後続遷移差し替え保護）を守る。
extension BrowserDownloadTests {
  /// `WebKitErrorDomain:102` 先着時に `runtime` を事前破棄せず実 `didBecome:` 後に完了・2 段階解放すること、
  /// `didFailProvisionalNavigation` 非到達でも `didBecome:` 起点で復帰完結すること、
  /// 非 102 エラー時は待機せず解放すること、および後続 `load` 差し替えを壊さないことを守る。
  func testUncommittedDownloadConversionHandlesOrderRaceMissingFailAndSupersededLoad() throws {
    let server = try LocalLoopbackHTTPServer(responses: [
      "/dl": .response(
        status: "200 OK", contentType: "application/octet-stream",
        headers: [("Content-Disposition", "attachment; filename=\"race-order.bin\"")],
        body: Data("race-ok".utf8)),
      "/dest": .html("<!doctype html><title>Dest</title><p>ok</p>"),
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

    let dlURL = server.url(for: "/dl")
    try assertEarlyPolicyInterruptedErrorWaitsForDidBecome(
      session: session, store: store, dlURL: dlURL, completed: { completed })
    try assertDidBecomeCompletesEmptyTabRecoveryWithoutFailProvisional(
      session: session, store: store, dlURL: dlURL, completed: { completed })
    try assertNonPolicyInterruptedErrorReleasesImmediately(
      session: session, store: store, hangURL: server.url(for: "/hang"))
    try assertSupersededLoadBeforeDidBecomeIsNotBroken(
      session: session, store: store, dlURL: dlURL, destURL: server.url(for: "/dest"),
      completed: { completed })
    try assertDelayedResponsePolicyDoesNotPolluteSupersededPending(
      session: session, store: store, dlURL: dlURL, destURL: server.url(for: "/dest"),
      completed: { completed })
  }

  private func assertEarlyPolicyInterruptedErrorWaitsForDidBecome(
    session: BrowserSession, store: BrowserStore, dlURL: URL,
    completed: () -> [BrowserDownloadItem]
  ) throws {
    let tab = try XCTUnwrap(session.openTab(url: nil, activate: true))
    let countBefore = completed().count
    session.load(dlURL)
    let runtime = try XCTUnwrap(session.runtimes[tab.id])

    var sawEarly102 = false
    var invalidatedAfter102 = true
    var keptInSessionAfter102 = false
    var pendingConvertedAfter102 = false
    let proxy = DownloadConversionRaceProxy(target: runtime)
    proxy.onAfterResponsePolicyDecision = { webView, policy in
      guard policy == .download, !sawEarly102 else { return }
      sawEarly102 = true
      let err102 = NSError(domain: "WebKitErrorDomain", code: 102)
      runtime.webView(
        webView, didFailProvisionalNavigation: runtime.pendingNavigation?.navigation,
        withError: err102)
      invalidatedAfter102 = runtime.isInvalidated
      keptInSessionAfter102 = session.runtimes[tab.id] === runtime
      pendingConvertedAfter102 = runtime.pendingNavigation?.didConvertToDownload == true
    }
    runtime.webView.navigationDelegate = proxy
    defer {
      withExtendedLifetime(proxy) {}
      if !runtime.isInvalidated { runtime.webView.navigationDelegate = runtime }
    }

    pumpMain(
      until: {
        completed().count == countBefore + 1 && session.runtimes[tab.id] == nil
          && runtime.isInvalidated
      }, timeout: 8, "code 102 先着後も実 didBecome: 経由でダウンロード完了と空タブ 2 段階解放が完走する")
    XCTAssertTrue(sawEarly102, "前提: decidePolicyFor(.download) 直後に code 102 を先行配送した")
    XCTAssertFalse(invalidatedAfter102, "code 102 先着時点では runtime を破棄せず didBecome: を待つ")
    XCTAssertTrue(keptInSessionAfter102, "code 102 先着時点ではセッション辞書から切り離さない")
    XCTAssertTrue(pendingConvertedAfter102, "code 102 先着時点では pendingNavigation を保持する")
    XCTAssertNil(store.tab(id: tab.id)?.url)
    let saved = try XCTUnwrap(completed().last?.destinationURL)
    XCTAssertEqual(try Data(contentsOf: saved), Data("race-ok".utf8))
  }

  private func assertDidBecomeCompletesEmptyTabRecoveryWithoutFailProvisional(
    session: BrowserSession, store: BrowserStore, dlURL: URL,
    completed: () -> [BrowserDownloadItem]
  ) throws {
    let tab = try XCTUnwrap(session.openTab(url: nil, activate: true))
    var notifiedNil = false
    session.onActiveDisplayChange = { runtime, preservingChrome in
      if runtime == nil, preservingChrome { notifiedNil = true }
    }
    defer { session.onActiveDisplayChange = nil }

    let countBefore = completed().count
    session.load(dlURL)
    let runtime = try XCTUnwrap(session.runtimes[tab.id])
    let proxy = DownloadConversionRaceProxy(target: runtime)
    proxy.suppressFailProvisional = true
    runtime.webView.navigationDelegate = proxy
    defer {
      withExtendedLifetime(proxy) {}
      if !runtime.isInvalidated { runtime.webView.navigationDelegate = runtime }
    }

    pumpMain(
      until: {
        completed().count == countBefore + 1 && session.runtimes[tab.id] == nil
          && runtime.isInvalidated
      }, timeout: 8, "didFailProvisionalNavigation 非到達でも didBecome: 起点で空タブ復帰が完結する")
    XCTAssertTrue(notifiedNil, "didBecome: 起点で onActiveDisplayChange(nil, true) が発火する")
    XCTAssertNil(store.tab(id: tab.id)?.url)
  }

  private func assertNonPolicyInterruptedErrorReleasesImmediately(
    session: BrowserSession, store: BrowserStore, hangURL: URL
  ) throws {
    let tab = try XCTUnwrap(session.openTab(url: nil, activate: true))
    session.load(hangURL)
    let runtime = try XCTUnwrap(session.runtimes[tab.id])
    pumpMain(
      until: { runtime.pendingNavigation?.didStartProvisional == true }, timeout: 6,
      "前提: /hang の暫定遷移が開始する")

    runtime.markPendingNavigationConvertedToDownload(responseURL: hangURL)
    let nav = try XCTUnwrap(runtime.pendingNavigation?.navigation)
    let cancelError = NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)
    runtime.webView(runtime.webView, didFailProvisionalNavigation: nav, withError: cancelError)

    XCTAssertNil(session.runtimes[tab.id], "非 102 エラー時は didBecome: を待たず空タブを解放する")
    XCTAssertTrue(runtime.isInvalidated)
    XCTAssertNil(store.tab(id: tab.id)?.url)
  }

  private func assertSupersededLoadBeforeDidBecomeIsNotBroken(
    session: BrowserSession, store: BrowserStore, dlURL: URL, destURL: URL,
    completed: () -> [BrowserDownloadItem]
  ) throws {
    let tab = try XCTUnwrap(session.openTab(url: nil, activate: true))
    let countBefore = completed().count
    session.load(dlURL)
    let runtime = try XCTUnwrap(session.runtimes[tab.id])

    var supersededBeforeDidBecome = false
    let proxy = DownloadConversionRaceProxy(target: runtime)
    proxy.onBeforeResponseDidBecome = {
      guard !supersededBeforeDidBecome else { return }
      supersededBeforeDidBecome = true
      _ = session.load(destURL)
    }
    runtime.webView.navigationDelegate = proxy
    defer {
      withExtendedLifetime(proxy) {}
      if !runtime.isInvalidated { runtime.webView.navigationDelegate = runtime }
    }

    pumpMain(
      until: {
        completed().count == countBefore + 1 && runtime.committedURL == destURL
          && !runtime.isLoading
      }, timeout: 8, "didBecome: 前に差し替えた後続遷移を壊さずダウンロードと後続ページ双方を完了する")
    XCTAssertTrue(supersededBeforeDidBecome)
    XCTAssertFalse(runtime.isInvalidated)
    XCTAssertTrue(session.runtimes[tab.id] === runtime)
    XCTAssertEqual(store.tab(id: tab.id)?.url, destURL)
  }

  private func assertDelayedResponsePolicyDoesNotPolluteSupersededPending(
    session: BrowserSession, store: BrowserStore, dlURL: URL, destURL: URL,
    completed: () -> [BrowserDownloadItem]
  ) throws {
    let tab = try XCTUnwrap(session.openTab(url: nil, activate: true))
    session.load(dlURL)
    let runtime = try XCTUnwrap(session.runtimes[tab.id])

    var supersededBeforeResponsePolicy = false
    var stalePolicy: WKNavigationResponsePolicy?
    var destPendingConvertedAfterStaleResponse: Bool?
    let proxy = DownloadConversionRaceProxy(target: runtime)
    proxy.onBeforeResponsePolicy = { response in
      guard !supersededBeforeResponsePolicy, response.response.url?.path == "/dl" else { return }
      supersededBeforeResponsePolicy = true
      _ = session.load(destURL)
    }
    proxy.onAfterResponsePolicyDecision = { _, policy in
      guard supersededBeforeResponsePolicy, stalePolicy == nil else { return }
      stalePolicy = policy
      destPendingConvertedAfterStaleResponse = runtime.pendingNavigation?.didConvertToDownload
    }
    runtime.webView.navigationDelegate = proxy
    defer {
      withExtendedLifetime(proxy) {}
      if !runtime.isInvalidated { runtime.webView.navigationDelegate = runtime }
    }

    pumpMain(
      until: {
        supersededBeforeResponsePolicy && stalePolicy != nil && runtime.committedURL == destURL
          && !runtime.isLoading
      }, timeout: 8, "先行ダウンロードの遅延 navigationResponse が後続 /dest を汚染せず完走する")
    XCTAssertEqual(stalePolicy, .download, "不一致の遅延応答でもダウンロード自体は .download を返す")
    XCTAssertEqual(
      destPendingConvertedAfterStaleResponse, false,
      "先行ダウンロードの遅延 navigationResponse で後続 /dest の pendingNavigation を汚染しない")
    XCTAssertFalse(runtime.isInvalidated)
    XCTAssertTrue(session.runtimes[tab.id] === runtime)
    XCTAssertEqual(store.tab(id: tab.id)?.url, destURL)

    // PSON 想定: 後続遷移が既に didStartProvisional == true でも URL 不一致なら汚染しない。
    let hangTab = try XCTUnwrap(session.openTab(url: nil, activate: true))
    let hangURL = dlURL.deletingLastPathComponent().appendingPathComponent("hang")
    session.load(hangURL)
    let hangRuntime = try XCTUnwrap(session.runtimes[hangTab.id])
    pumpMain(
      until: { hangRuntime.pendingNavigation?.didStartProvisional == true }, timeout: 5,
      "/hang の暫定遷移開始")
    hangRuntime.markPendingNavigationConvertedToDownload(responseURL: dlURL)
    XCTAssertFalse(
      hangRuntime.pendingNavigation?.didConvertToDownload == true,
      "didStartProvisional == true でも URL 不一致の遅延応答ではマークしない")
    hangRuntime.stopLoading()
    _ = completed()
  }
}

/// ダウンロード変換の IPC 到着順序と `didFailProvisionalNavigation` 非到達を決定論的に再現する薄い委譲ラッパー。
@MainActor
final class DownloadConversionRaceProxy: NSObject, WKNavigationDelegate {
  weak var target: BrowserTabRuntime?
  var suppressFailProvisional = false
  var onBeforeResponsePolicy: ((WKNavigationResponse) -> Void)?
  var onAfterResponsePolicyDecision: ((WKWebView, WKNavigationResponsePolicy) -> Void)?
  var onBeforeResponseDidBecome: (() -> Void)?

  init(target: BrowserTabRuntime) {
    self.target = target
  }

  func webView(
    _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
    decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
  ) {
    guard let target else {
      decisionHandler(.cancel)
      return
    }
    target.webView(webView, decidePolicyFor: navigationAction, decisionHandler: decisionHandler)
  }

  func webView(
    _ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
    decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void
  ) {
    onBeforeResponsePolicy?(navigationResponse)
    guard let target else {
      decisionHandler(.cancel)
      return
    }
    target.webView(webView, decidePolicyFor: navigationResponse) { policy in
      self.onAfterResponsePolicyDecision?(webView, policy)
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
    onBeforeResponseDidBecome?()
    target?.webView(webView, navigationResponse: navigationResponse, didBecome: download)
  }

  func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
    target?.webView(webView, didStartProvisionalNavigation: navigation)
  }

  func webView(
    _ webView: WKWebView,
    didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!
  ) {
    target?.webView(webView, didReceiveServerRedirectForProvisionalNavigation: navigation)
  }

  func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
    target?.webView(webView, didCommit: navigation)
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    target?.webView(webView, didFinish: navigation)
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    target?.webView(webView, didFail: navigation, withError: error)
  }

  func webView(
    _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
    withError error: Error
  ) {
    if suppressFailProvisional { return }
    target?.webView(webView, didFailProvisionalNavigation: navigation, withError: error)
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    target?.webViewWebContentProcessDidTerminate(webView)
  }
}
