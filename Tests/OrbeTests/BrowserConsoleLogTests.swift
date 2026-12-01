import AppKit
import OrbeTestSupport
import WebKit
import XCTest

@testable import Orbe

/// タブ単位の Console / Network 自動収集・文書世代（`docId`）と非スクリプト遷移の境界クリア・
/// 赤エラーバッジ集計規則・500 件上限・Bidi 無害化・CSP 非依存 JS 評価および `invalidate()` 解放を守る。
///
/// 壊れると何が起きるか。別ページや非スクリプト文書（`text/plain`・画像・PDF）へ遷移しても
/// 旧ページのエラーや赤バッジが消えない、旧ページの遅延通知が新ページへ混入する、
/// `AbortError` / `xhr.abort` や 4xx で赤バッジが誤点灯する、`unsafe-eval` 禁止 CSP 下で
/// JS 評価が失敗する、宣言文の `undefined` がエラー扱いになる、あるいは `WKUserContentController` が循環リークする。
@MainActor
final class BrowserConsoleLogTests: OrbeTestCase {
  /// 文書境界状態機械: 通常遷移（`didCommit` → `documentStart`）後に非スクリプト文書へ移るとクリアされ
  /// 引退済み `docId` の遅延通知を再採用しない。`documentStart` 先着→`didCommit` 後着では初期エラーを消さない。
  func testDocumentCommitPhaseClearsNonScriptNavigationAndBlocksRetiredDocId() {
    let log = BrowserConsoleLog(now: { Date(timeIntervalSince1970: 1_800_000_000) })
    let page1URL = URL(string: "http://127.0.0.1:8000/page1")!
    let plainURL = URL(string: "http://127.0.0.1:8000/plain.txt")!

    let localOrigin = BrowserConsoleLog.OriginKey(scheme: "http", host: "127.0.0.1", port: 8000)

    // 1. 通常 HTML: didCommit 先着 → documentStart 後着 → エラー記録。
    log.handleDidCommit(url: page1URL)
    log.handleScriptPayload(
      ["kind": "documentStart", "docId": "doc-1", "url": page1URL.absoluteString],
      senderOrigin: localOrigin)
    log.handleScriptPayload(
      ["kind": "console", "docId": "doc-1", "level": "error", "message": "err-1"],
      senderOrigin: localOrigin)
    XCTAssertEqual(log.entries.count, 1)
    XCTAssertEqual(log.errorCount, 1)

    // 2. 非スクリプト文書へ遷移: handleDidCommit で必ずクリアされ、旧 doc-1 の遅延通知も再採用しない。
    log.handleDidCommit(url: plainURL)
    XCTAssertTrue(log.entries.isEmpty, "非スクリプト文書への didCommit で旧ログを消す")
    XCTAssertEqual(log.errorCount, 0, "非スクリプト文書への didCommit で赤バッジを 0 へ戻す")
    log.handleScriptPayload(
      ["kind": "console", "docId": "doc-1", "level": "error", "message": "late-err"],
      senderOrigin: localOrigin)
    XCTAssertTrue(log.entries.isEmpty, "引退済み docId の遅延メッセージは再採用しない")
    log.handleScriptPayload(
      ["kind": "documentStart", "docId": "doc-1", "url": page1URL.absoluteString],
      senderOrigin: localOrigin)
    XCTAssertTrue(log.entries.isEmpty, "引退済み docId の documentStart も無視する")

    // 3. documentStart 先着 → 初期エラー記録 → didCommit 後着: 新文書の初期エラーを消さない。
    log.handleScriptPayload(
      ["kind": "documentStart", "docId": "doc-2", "url": "http://127.0.0.1:8000/page2"],
      senderOrigin: localOrigin)
    log.handleScriptPayload(
      ["kind": "console", "docId": "doc-2", "level": "error", "message": "boot-err"],
      senderOrigin: localOrigin)
    log.handleDidCommit(url: URL(string: "http://127.0.0.1:8000/page2")!)
    XCTAssertEqual(log.entries.map(\.message), ["boot-err"], "新文書の初期エラーは didCommit で消さない")
    XCTAssertEqual(log.errorCount, 1)
  }

  /// 500 件上限の古い順破棄、フィルタ分類、`clear()`、および Bidi/制御文字サニタイズ（改行・タブ維持）を守る。
  func testBufferLimitsFilteringClearAndSanitization() {
    let log = BrowserConsoleLog(now: { Date(timeIntervalSince1970: 1_800_000_000) })
    for i in 0..<(BrowserConsoleLog.maxEntries + 5) {
      log.appendConsoleEntry(level: .log, message: "msg-\(i)")
    }
    XCTAssertEqual(log.entries.count, BrowserConsoleLog.maxEntries)
    XCTAssertEqual(log.entries.first?.message, "msg-5", "上限超過時は最古から破棄する")

    log.clear()
    XCTAssertTrue(log.entries.isEmpty)
    XCTAssertEqual(log.errorCount, 0)

    log.appendConsoleEntry(level: .info, message: "i")
    log.appendConsoleEntry(level: .warn, message: "w")
    log.appendConsoleEntry(level: .error, message: "e")
    log.appendConsoleEntry(level: .evalError, message: "ee")
    XCTAssertEqual(log.filteredEntries(filter: .all).count, 4)
    XCTAssertEqual(log.filteredEntries(filter: .warnings).map(\.message), ["w"])
    XCTAssertEqual(log.filteredEntries(filter: .errors).map(\.message), ["e", "ee"])
    XCTAssertEqual(log.errorCount, 1, "evalError は赤バッジへ加算しない")

    let dirty = "a\u{202E}b\u{0000}\nc\td\u{2028}e"
    XCTAssertEqual(BrowserConsoleLog.sanitize(dirty, limit: 100), "ab\nc\td\ne")
    XCTAssertEqual(BrowserConsoleLog.sanitize("abcdef", limit: 3), "abc")
  }

  /// 本物の `WKWebView` で Console/Network を収集し赤バッジ対象規則（`AbortError`/4xx 非加算・5xx/例外加算）を守り、
  /// `text/plain` 遷移で自動クリアし、`invalidate()` 後にランタイムと WebView がリークせず解放される。
  func testRealWebViewCollectsConsoleAndNetworkClearsOnPlainTextAndReleasesOnInvalidate() throws {
    let closedPort = try LocalLoopbackHTTPServer.reserveClosedPort()
    let html = makeCollectionTestHTML(closedPort: closedPort)
    let server = try LocalLoopbackHTTPServer(responses: [
      "/collect": .html(html),
      "/ok": .response(status: "200 OK", contentType: "text/plain", body: Data("ok".utf8)),
      "/notfound": .response(status: "404 Not Found", contentType: "text/plain", body: Data()),
      "/err500": .response(
        status: "500 Internal Server Error", contentType: "text/plain", body: Data()),
      "/slow": .hang,
      "/plain": .response(
        status: "200 OK", contentType: "text/plain; charset=utf-8", body: Data("plain body".utf8)),
    ])
    defer { server.stop() }

    weak var weakRuntime: BrowserTabRuntime?
    weak var weakWebView: WKWebView?
    autoreleasepool {
      let runtime = makeRuntime()
      weakRuntime = runtime
      weakWebView = runtime.webView
      XCTAssertTrue(runtime.webView.isInspectable, "Safari Web Inspector が有効")

      loadAndWait(runtime, url: server.url(for: "/collect"))
      pumpMain(
        until: {
          runtime.consoleLog.networkEntries.count >= 8 && runtime.consoleLog.errorCount >= 6
        },
        timeout: 8, "全 Console / Network イベントが揃う")

      assertCollectedConsoleAndNetwork(runtime.consoleLog)

      // text/plain（非スクリプト文書）へ遷移するとログ・Network・赤バッジがすべて消去される。
      loadAndWait(runtime, url: server.url(for: "/plain"))
      XCTAssertTrue(runtime.consoleLog.entries.isEmpty, "text/plain 遷移で Console ログがクリアされる")
      XCTAssertTrue(runtime.consoleLog.networkEntries.isEmpty, "text/plain 遷移で Network ログがクリアされる")
      XCTAssertEqual(runtime.consoleLog.errorCount, 0, "text/plain 遷移で赤バッジが 0 に戻る")

      runtime.invalidate()
    }
    pumpMain(
      until: { weakRuntime == nil && weakWebView == nil }, timeout: 5,
      "WeakScriptMessageHandler と invalidate により循環リークなく解放される")
    XCTAssertNil(weakRuntime)
    XCTAssertNil(weakWebView)
  }

  /// `unsafe-eval` 禁止 CSP 下でもインライン整形評価（DOM・循環・Map/Set・undefined）が動作し、
  /// 複数文・宣言文（`undefined` 返却含む）のフォールバックが正常結果になり、遷移跨ぎの旧結果を破棄する。
  func testRealWebViewEvaluatesUnderStrictCSPWithStatementFallbackAndTransitionGuard() throws {
    let server = try LocalLoopbackHTTPServer(responses: [
      "/csp": .response(
        status: "200 OK",
        contentType: "text/html; charset=utf-8",
        headers: [("Content-Security-Policy", "default-src 'self'; script-src 'self'")],
        body: Data(
          "<!doctype html><html><body><div id='hero' class='box main'>hi</div></body></html>".utf8)
      ),
      "/next": .html("<!doctype html><html><body>next</body></html>"),
    ])
    defer { server.stop() }

    let runtime = makeRuntime()
    defer { runtime.invalidate() }
    loadAndWait(runtime, url: server.url(for: "/csp"))

    // 1. 式評価: DOM 要素・循環オブジェクト・Map/Set・undefined・実行時例外（赤バッジ非加算）。
    XCTAssertEqual(
      evalAndLast(runtime, "document.getElementById('hero')").message, "<div#hero.box.main>")
    let circular = evalAndLast(runtime, "(() => { const o = { a: 1 }; o.self = o; return o; })()")
    XCTAssertEqual(circular.level, .evalResult)
    XCTAssertTrue(circular.message.contains("[Circular]"), "循環参照を安全に整形する: \(circular.message)")
    XCTAssertEqual(evalAndLast(runtime, "new Set([1, 2])").message, "Set(2) { 1, 2 }")
    XCTAssertEqual(evalAndLast(runtime, "undefined").message, "undefined")

    let runtimeErr = evalAndLast(runtime, "(() => { throw new Error('boom'); })()")
    XCTAssertEqual(runtimeErr.level, .evalError)
    XCTAssertTrue(runtimeErr.message.contains("boom"), "評価例外でもエラー本文を失わない: \(runtimeErr.message)")
    XCTAssertEqual(runtime.consoleLog.errorCount, 0, "JS 評価例外は赤バッジへ加算しない")

    // 2. 複数文・宣言文（パース段階 SyntaxError からの 1 回フォールバック）。
    let multiStmt = evalAndLast(runtime, "const a = 2; a + 3;")
    XCTAssertEqual(multiStmt.level, .evalResult)
    XCTAssertEqual(multiStmt.message, "5")

    let declOnly = evalAndLast(runtime, "const declaredOnly = 42;")
    XCTAssertEqual(
      declOnly.level, .evalResult,
      "undefined を返す宣言文のフォールバックは .evalError にせず .evalResult にする")
    XCTAssertEqual(declOnly.message, "undefined")

    // 3. 評価完了前に別文書へ遷移した場合、旧文書の評価結果を新文書ログへ混入させない。
    runtime.consoleLog.clear()
    var staleDone = false
    runtime.consoleLog.evaluateJavaScript("1 + 1", in: runtime.webView) { staleDone = true }
    loadAndWait(runtime, url: server.url(for: "/next"))
    pumpMain(until: { staleDone }, timeout: 5, "旧評価コールバックが終わる")
    XCTAssertTrue(
      runtime.consoleLog.entries.allSatisfy { $0.level != .evalResult },
      "遷移を跨いだ旧文書の評価結果を新文書ログへ追記しない")
  }

  // MARK: - 補助

  private func makeRuntime() -> BrowserTabRuntime {
    let store = BrowserDataStoreRegistry().store(for: UUID())
    return BrowserTabRuntime(tabId: UUID(), profileId: UUID(), dataStore: store)
  }

  private func loadAndWait(_ runtime: BrowserTabRuntime, url: URL) {
    var finished = false
    runtime.onNavigationFinish = { finished = true }
    runtime.load(url)
    pumpMain(until: { finished }, timeout: 5, "\(url.path) の読込完了")
  }

  private func evalAndLast(_ runtime: BrowserTabRuntime, _ code: String) -> BrowserConsoleEntry {
    var done = false
    runtime.consoleLog.evaluateJavaScript(code, in: runtime.webView) { done = true }
    pumpMain(until: { done }, timeout: 5, "評価完了: \(code)")
    return runtime.consoleLog.entries.last!
  }

  private func assertCollectedConsoleAndNetwork(_ log: BrowserConsoleLog) {
    XCTAssertTrue(log.entries.contains { $0.level == .log && $0.message == "hello log" })
    XCTAssertTrue(log.entries.contains { $0.level == .warn && $0.message == "hello warn" })
    XCTAssertTrue(log.entries.contains { $0.level == .error && $0.message == "hello err" })
    XCTAssertTrue(
      log.entries.contains { $0.level == .error && $0.message.contains("uncaught-boom") })
    XCTAssertTrue(
      log.entries.contains { $0.level == .error && $0.message.contains("promise-boom") })

    let abortedEntries = log.networkEntries.filter(\.aborted)
    XCTAssertEqual(abortedEntries.count, 2, "fetch AbortError と XHR abort の 2 件が aborted で記録される")
    XCTAssertTrue(log.networkEntries.contains { $0.status == 200 && $0.transport == "fetch" })
    XCTAssertTrue(log.networkEntries.contains { $0.status == 404 && $0.isClientError })
    XCTAssertTrue(log.networkEntries.contains { $0.status == 500 && $0.transport == "fetch" })
    XCTAssertTrue(log.networkEntries.contains { $0.status == 500 && $0.transport == "xhr" })
    XCTAssertTrue(log.networkEntries.contains { $0.status == 0 && !$0.aborted })
    // 赤バッジ対象: console.error(1) + error(1) + rejection(1) + fetch 500(1) + fetch net err(1) + xhr 500(1) = 6
    XCTAssertEqual(log.errorCount, 6, "4xx と fetch/XHR の正常中断は赤バッジへ加算しない")
  }

  private func makeCollectionTestHTML(closedPort: UInt16) -> String {
    """
    <!doctype html><html><body><script>
      console.log("hello log");
      console.warn("hello warn");
      console.error("hello err");
      setTimeout(() => { throw new Error("uncaught-boom"); }, 0);
      Promise.reject("promise-boom");
      fetch("/ok");
      fetch("/notfound");
      fetch("/err500");
      fetch("http://127.0.0.1:\(closedPort)/down").catch(() => {});
      const ac = new AbortController();
      fetch("/slow", { signal: ac.signal }).catch(() => {});
      ac.abort();
      const x1 = new XMLHttpRequest(); x1.open("GET", "/ok"); x1.send();
      const x2 = new XMLHttpRequest(); x2.open("GET", "/err500"); x2.send();
      const x3 = new XMLHttpRequest(); x3.open("GET", "/slow"); x3.send(); x3.abort();
    </script></body></html>
    """
  }
}
