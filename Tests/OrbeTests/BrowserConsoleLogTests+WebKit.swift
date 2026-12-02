import OrbeTestSupport
import WebKit
import XCTest

@testable import Orbe

/// 実 `WKWebView` 上の Console / Network 自動収集・BFCache 往復後の継続収集・
/// クロスオリジン iframe からの `orbeConsole` 遮断・CSP 非依存評価整形（末尾 `;`・例外 getter・共有参照・`Map`/`Set`/`Node`）・
/// 同期 `handleDidCommit` 世代ガード・`opaque`/`AbortSignal.timeout`/`Request.signal`/XHR 再利用を守る。
extension BrowserConsoleLogTests {
  /// 本物の `WKWebView` で Console/Network を収集し赤バッジ対象規則（`AbortError`/4xx 非加算・5xx/例外加算）を守り、
  /// `text/plain` 遷移で自動クリアし、`invalidate()` 後にランタイムと WebView がリークせず解放される。
  func testRealWebViewCollectsConsoleAndNetworkClearsOnPlainTextAndReleasesOnInvalidate() throws {
    let closedPort = try LocalLoopbackHTTPServer.reserveClosedPort()
    let server = try LocalLoopbackHTTPServer(responses: [
      "/collect": .html(makeCollectionTestHTML(closedPort: closedPort)),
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
        }, timeout: 8, "全 Console / Network イベントが揃う")
      assertCollectedConsoleAndNetwork(runtime.consoleLog)

      loadAndWait(runtime, url: server.url(for: "/plain"))
      XCTAssertTrue(runtime.consoleLog.entries.isEmpty)
      XCTAssertTrue(runtime.consoleLog.networkEntries.isEmpty)
      XCTAssertEqual(runtime.consoleLog.errorCount, 0)
      runtime.invalidate()
    }
    pumpMain(
      until: { weakRuntime == nil && weakWebView == nil }, timeout: 5,
      "WeakScriptMessageHandler と invalidate により循環リークなく解放される")
    XCTAssertNil(weakRuntime)
    XCTAssertNil(weakWebView)
  }

  /// `unsafe-eval` 禁止 CSP 下でも末尾 `;` 単一式整形・例外 getter・非循環共有参照・`Map`/`Set`/`Node`・
  /// 複数文の `[Unserializable value]` が正しく記録され、同期 `handleDidCommit` 後の遅延評価が破棄される。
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

    assertCSPEvalFormattingAndFallbacks(runtime: runtime)

    // 決定論的な遷移跨ぎ評価破棄: 成功/例外の両評価を発行直後に同期 handleDidCommit し、
    // 完了後に .evalResult も .evalError も混入しない（entries.isEmpty）ことを検証する。
    runtime.consoleLog.clear()
    var staleOkDone = false
    var staleErrDone = false
    runtime.consoleLog.evaluateJavaScript("1 + 1", in: runtime.webView) { staleOkDone = true }
    runtime.consoleLog.evaluateJavaScript(
      "(() => { throw new Error('stale-err'); })()", in: runtime.webView
    ) { staleErrDone = true }
    XCTAssertEqual(runtime.consoleLog.entries.count, 2, "前提: 同期で evalInput 2 件が積まれている")
    XCTAssertFalse(staleOkDone || staleErrDone, "前提: 同期 handleDidCommit 時点で IPC 未完了")

    runtime.consoleLog.handleDidCommit(url: server.url(for: "/next"))
    XCTAssertTrue(runtime.consoleLog.entries.isEmpty)
    pumpMain(until: { staleOkDone && staleErrDone }, timeout: 5, "旧世代の成功/例外評価が両方完了する")
    XCTAssertTrue(
      runtime.consoleLog.entries.isEmpty,
      "遷移跨ぎの旧評価完了で .evalResult も .evalError も追記されない")
    XCTAssertEqual(runtime.consoleLog.errorCount, 0)
  }

  /// 実 `WKWebView` の BFCache `goBack()` / `goForward()` 後も新 `docId` へ切り替わり、
  /// 前文書ログを消去したうえで Console / Network / 赤バッジ収集が継続することを守る。
  func testRealWebViewCollectsConsoleAndNetworkAfterBFCacheBackForward() throws {
    let pageHTML = """
      <!doctype html><html><body><script>
        window.__persistedCount = 0;
        window.addEventListener("pageshow", (ev) => {
          if (ev.persisted) window.__persistedCount += 1;
        });
      </script></body></html>
      """
    let server = try LocalLoopbackHTTPServer(responses: [
      "/page-a": .html(pageHTML),
      "/page-b": .html(pageHTML),
      "/ok": .response(status: "200 OK", contentType: "text/plain", body: Data("ok".utf8)),
      "/err500": .response(
        status: "500 Internal Server Error", contentType: "text/plain", body: Data()),
    ])
    defer { server.stop() }

    let runtime = makeRuntime()
    defer { runtime.invalidate() }
    hostWebView(runtime.webView)

    loadAndWait(runtime, url: server.url(for: "/page-a"))
    runtime.webView.evaluateJavaScript("console.error('a-1');", completionHandler: nil)
    pumpMain(until: { runtime.consoleLog.errorCount == 1 }, timeout: 5, "A の初回エラー記録")

    loadAndWait(runtime, url: server.url(for: "/page-b"))
    runtime.webView.evaluateJavaScript("console.error('b-1');", completionHandler: nil)
    pumpMain(until: { runtime.consoleLog.errorCount == 1 }, timeout: 5, "B の初回エラー記録")

    // goBack() で BFCache 復元された A が前ページログを消去し、Console / Network / 赤バッジを継続収集する。
    var backFinished = false
    runtime.onNavigationFinish = { backFinished = true }
    runtime.goBack()
    pumpMain(until: { backFinished }, timeout: 5, "A へ戻る遷移完了")
    XCTAssertEqual(
      evalInt(runtime.webView, "window.__persistedCount"), 1,
      "前提: 通常再読込ではなく BFCache から復元されたページで検証する")
    XCTAssertTrue(runtime.consoleLog.entries.isEmpty)
    XCTAssertEqual(runtime.consoleLog.errorCount, 0)

    runtime.webView.evaluateJavaScript(
      "console.log('a-back'); console.error('a-back-err'); fetch('/err500');",
      completionHandler: nil)
    pumpMain(
      until: {
        runtime.consoleLog.entries.contains { $0.message == "a-back" }
          && runtime.consoleLog.networkEntries.contains { $0.status == 500 }
          && runtime.consoleLog.errorCount == 2
      }, timeout: 5, "BFCache goBack 後の Console / Network / 赤バッジが継続収集される")

    // goForward() で BFCache 復元された B も継続収集する。
    var fwdFinished = false
    runtime.onNavigationFinish = { fwdFinished = true }
    runtime.goForward()
    pumpMain(until: { fwdFinished }, timeout: 5, "B へ進む遷移完了")
    XCTAssertEqual(evalInt(runtime.webView, "window.__persistedCount"), 1, "前提: B も BFCache 復元")
    XCTAssertEqual(runtime.consoleLog.errorCount, 0)

    runtime.webView.evaluateJavaScript(
      "console.error('b-fwd'); const x = new XMLHttpRequest(); x.open('GET', '/ok'); x.send();",
      completionHandler: nil)
    pumpMain(
      until: {
        runtime.consoleLog.entries.contains { $0.message == "b-fwd" }
          && runtime.consoleLog.networkEntries.contains {
            $0.status == 200 && $0.transport == "xhr"
          }
          && runtime.consoleLog.errorCount == 1
      }, timeout: 5, "BFCache goForward 後の Console / Network / 赤バッジが継続収集される")
  }

  /// 実 `WKWebView` のクロスオリジン iframe からの `orbeConsole` 送信（偽 `documentStart`・偽エラー・偽 500）を
  /// `frameInfo.isMainFrame` で遮断し、親ログ保護とメインフレーム正常受理の対を守る。
  func testRealWebViewBlocksOrbeConsoleMessagesFromCrossOriginIframe() throws {
    let crossServer = try LocalLoopbackHTTPServer(responses: [
      "/cross": .html(
        """
        <!doctype html><html><body><script>
          const h = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.orbeConsole;
          if (h) {
            h.postMessage({ kind: "documentStart", docId: "evil-doc", url: location.href });
            h.postMessage({ kind: "console", docId: "evil-doc", level: "error", message: "iframe-spoof" });
            h.postMessage({ kind: "network", docId: "evil-doc", transport: "fetch",
              method: "GET", url: "/spoof", status: 500, statusText: "Err", durationMs: 1 });
          }
          parent.postMessage("cross-posted", "*");
        </script></body></html>
        """)
    ])
    let crossURL = crossServer.url(for: "/cross").absoluteString
    let mainServer = try LocalLoopbackHTTPServer(responses: [
      "/main": .html(
        """
        <!doctype html><html><body>
          <script>
            window.__crossPosted = false;
            window.addEventListener("message", (ev) => {
              if (ev.data === "cross-posted") window.__crossPosted = true;
            });
            console.error("main-legit");
          </script>
          <iframe src="\(crossURL)"></iframe>
        </body></html>
        """)
    ])
    defer {
      crossServer.stop()
      mainServer.stop()
    }

    let runtime = makeRuntime()
    defer { runtime.invalidate() }
    loadAndWait(runtime, url: mainServer.url(for: "/main"))
    pumpMain(
      until: {
        runtime.consoleLog.errorCount == 1 && self.evalBool(runtime.webView, "window.__crossPosted")
      }, timeout: 5, "メインログ記録とクロスオリジン iframe 送信が完了する")

    // クロスオリジン iframe は別 WebContent 経路になり得るため、短時間見張って混入・消去が無いことを確認。
    XCTAssertTrue(
      holds(for: 0.2) {
        runtime.consoleLog.entries.contains { $0.message == "main-legit" }
          && !runtime.consoleLog.entries.contains { $0.message == "iframe-spoof" }
          && runtime.consoleLog.networkEntries.isEmpty
          && runtime.consoleLog.errorCount == 1
      }, "クロスオリジン iframe の orbeConsole 送信で親ログ消去も偽ログ注入も起きない")

    // 対の確かめ: メインフレーム自身の後続ログは通常どおり受理される。
    runtime.webView.evaluateJavaScript("console.log('main-after');", completionHandler: nil)
    pumpMain(
      until: { runtime.consoleLog.entries.contains { $0.message == "main-after" } }, timeout: 5,
      "メインフレーム自身の後続ログは受理される")
  }

  /// `fetch` の `no-cors`（`opaque`）正常扱い・`AbortSignal.timeout()` 失敗分類・`Request.signal` 中断と元例外保持・
  /// および進行中 XHR の再利用（再 `open`→`send`）による非重複記録を守る。
  func testRealWebViewFetchOpaqueTimeoutRequestSignalErrorIdentityAndXHRReuse() throws {
    let crossServer = try LocalLoopbackHTTPServer(responses: [
      "/opaque": .response(status: "200 OK", contentType: "text/plain", body: Data("ok".utf8))
    ])
    let mainServer = try LocalLoopbackHTTPServer(responses: [
      "/page": .html(
        makeNetworkEdgeHTML(opaqueURL: crossServer.url(for: "/opaque").absoluteString)),
      "/slow-timeout": .hang,
      "/slow-req-signal": .hang,
      "/slow-identity": .hang,
      "/slow-xhr": .hang,
      "/ok-reuse-1": .response(status: "200 OK", contentType: "text/plain", body: Data("1".utf8)),
      "/ok-reuse-2": .response(status: "200 OK", contentType: "text/plain", body: Data("2".utf8)),
    ])
    defer {
      crossServer.stop()
      mainServer.stop()
    }

    let runtime = makeRuntime()
    defer { runtime.invalidate() }
    loadAndWait(runtime, url: mainServer.url(for: "/page"))
    pumpMain(
      until: {
        runtime.consoleLog.networkEntries.count >= 6
          && self.evalBool(runtime.webView, "window.__xhrDone")
          && self.evalBool(runtime.webView, "window.__identityDone")
      }, timeout: 6, "6 件の fetch/XHR ケースがすべて完了する")

    let entries = runtime.consoleLog.networkEntries
    let opaque = try XCTUnwrap(entries.first { $0.url.hasSuffix("/opaque") })
    XCTAssertTrue(
      opaque.isOpaque && opaque.status == 0 && !opaque.aborted && !opaque.isFailureError)

    let timedOut = try XCTUnwrap(entries.first { $0.url.hasSuffix("/slow-timeout") })
    XCTAssertTrue(!timedOut.aborted && timedOut.statusText == "Timeout" && timedOut.isFailureError)

    let reqAborted = try XCTUnwrap(entries.first { $0.url.hasSuffix("/slow-req-signal") })
    XCTAssertTrue(
      reqAborted.aborted && reqAborted.statusText == "aborted" && !reqAborted.isFailureError)
    XCTAssertTrue(
      evalBool(runtime.webView, "window.__sameErr"),
      "Object.create(null) reject でもラッパーが TypeError ですり替えず元例外参照を保持する")

    let xhrEntries = entries.filter { $0.transport == "xhr" }
    XCTAssertEqual(xhrEntries.map(\.url), ["/ok-reuse-1", "/ok-reuse-2"])
    XCTAssertEqual(runtime.consoleLog.errorCount, 1, "赤バッジは AbortSignal.timeout の 1 件のみ")
  }

  // MARK: - 補助

  private func makeNetworkEdgeHTML(opaqueURL: String) -> String {
    """
    <!doctype html><html><body><script>
      window.__sameErr = false; window.__identityDone = false; window.__xhrDone = false;
      fetch("\(opaqueURL)", { mode: "no-cors" });
      fetch("/slow-timeout", { signal: AbortSignal.timeout(30) }).catch(() => {});
      const reqAc = new AbortController();
      const req = new Request("/slow-req-signal", { signal: reqAc.signal });
      fetch(req).catch(() => {});
      reqAc.abort({ tag: "req-cancel" });
      const sentinel = Object.create(null);
      const idAc = new AbortController();
      idAc.abort(sentinel);
      fetch("/slow-identity", { method: { toString: () => "post" }, signal: idAc.signal }).catch((e) => {
        window.__sameErr = (e === sentinel);
        window.__identityDone = true;
      });
      const xhr = new XMLHttpRequest();
      xhr.open("GET", "/slow-xhr"); xhr.send();
      xhr.open("GET", "/ok-reuse-1");
      xhr.onload = () => {
        setTimeout(() => {
          xhr.onload = () => { window.__xhrDone = true; };
          xhr.open("GET", "/ok-reuse-2"); xhr.send();
        }, 0);
      };
      xhr.send();
    </script></body></html>
    """
  }

  private func assertCSPEvalFormattingAndFallbacks(runtime: BrowserTabRuntime) {
    // 1. 単一式・末尾セミコロン付き単一式・循環/非循環共有参照・Map/Set/Node・例外 getter・実行時例外。
    XCTAssertEqual(
      evalAndLast(runtime, "document.getElementById('hero')").message, "<div#hero.box.main>")
    XCTAssertEqual(
      evalAndLast(runtime, "document.getElementById('hero');").message, "<div#hero.box.main>",
      "末尾 ; 付き単一式も生フォールバックへ落とさず整形評価する")
    let circular = evalAndLast(runtime, "(() => { const o = { a: 1 }; o.self = o; return o; })()")
    XCTAssertEqual(circular.level, .evalResult)
    XCTAssertTrue(circular.message.contains("[Circular]"))
    XCTAssertEqual(
      evalAndLast(runtime, "(() => { const s = { x: 1 }; return [s, s]; })()").message,
      "[{ x: 1 }, { x: 1 }]", "非循環の共有参照を [Circular] と誤表示しない")
    XCTAssertEqual(
      evalAndLast(runtime, "new Map([['a', 1], ['b', 2]])").message,
      #"Map(2) { "a" => 1, "b" => 2 }"#)
    XCTAssertEqual(evalAndLast(runtime, "new Set([1, 2])").message, "Set(2) { 1, 2 }")
    XCTAssertEqual(evalAndLast(runtime, "document.createTextNode('hi')").message, "[#text]")
    XCTAssertEqual(evalAndLast(runtime, "undefined").message, "undefined")

    let badGetter = evalAndLast(
      runtime, "({ ok: 1, get bad() { throw new Error('boom'); } })")
    XCTAssertEqual(badGetter.level, .evalResult, "例外 getter の整形失敗で .evalError に化けない")
    XCTAssertEqual(badGetter.message, "{ ok: 1, bad: [Unreadable] }")
    let badProxy = evalAndLast(
      runtime, "new Proxy({}, { ownKeys() { throw new Error('k'); } })")
    XCTAssertEqual(badProxy.level, .evalResult)
    XCTAssertEqual(badProxy.message, "[object Object]")

    let runtimeErr = evalAndLast(runtime, "(() => { throw new Error('boom'); })()")
    XCTAssertEqual(runtimeErr.level, .evalError)
    XCTAssertTrue(runtimeErr.message.contains("boom"))
    XCTAssertEqual(runtime.consoleLog.errorCount, 0, "JS 評価例外は赤バッジへ加算しない")

    // 2. 複数文・宣言文・非ブリッジ値の生フォールバック。
    let multiStmt = evalAndLast(runtime, "const a = 2; a + 3;")
    XCTAssertEqual(multiStmt.level, .evalResult)
    XCTAssertEqual(multiStmt.message, "5")
    let declOnly = evalAndLast(runtime, "const declaredOnly = 42;")
    XCTAssertEqual(declOnly.level, .evalResult)
    XCTAssertEqual(declOnly.message, "undefined")
    let unserializable = evalAndLast(runtime, "const h = document.getElementById('hero'); h;")
    XCTAssertEqual(unserializable.level, .evalResult)
    XCTAssertEqual(unserializable.message, "[Unserializable value]")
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
    XCTAssertEqual(log.errorCount, 6, "4xx と fetch/XHR の正常中断は赤バッジへ加算しない")
  }

  private func makeCollectionTestHTML(closedPort: UInt16) -> String {
    """
    <!doctype html><html><body><script>
      console.log("hello log"); console.warn("hello warn"); console.error("hello err");
      setTimeout(() => { throw new Error("uncaught-boom"); }, 0);
      Promise.reject("promise-boom");
      fetch("/ok"); fetch("/notfound"); fetch("/err500");
      fetch("http://127.0.0.1:\(closedPort)/down").catch(() => {});
      const ac = new AbortController();
      fetch("/slow", { signal: ac.signal }).catch(() => {}); ac.abort();
      const x1 = new XMLHttpRequest(); x1.open("GET", "/ok"); x1.send();
      const x2 = new XMLHttpRequest(); x2.open("GET", "/err500"); x2.send();
      const x3 = new XMLHttpRequest(); x3.open("GET", "/slow"); x3.send(); x3.abort();
    </script></body></html>
    """
  }

  /// ページ側がネイティブ関数・prototype・`window.webkit.messageHandlers` を改ざんしても
  /// ページ動作と収集が壊れないこと、`fetch` の Promise 透過返却、巨大コレクション／IPC 境界防御、
  /// および `WeakScriptMessageHandler` の真の弱参照プロキシ性を守る。
  func testBootstrapTamperResilienceDoSBoundsAndWeakScriptMessageHandlerProxy() throws {
    // 1. WeakScriptMessageHandler がクロージャ内で target を強参照せず解放を妨げない。
    final class DummyTarget {}
    weak var weakTarget: DummyTarget?
    var handler: WeakScriptMessageHandler?
    do {
      let target = DummyTarget()
      weakTarget = target
      handler = WeakScriptMessageHandler(target: target) { _, _ in }
      XCTAssertNotNil(weakTarget)
    }
    XCTAssertNil(weakTarget, "WeakScriptMessageHandler は target を弱参照のみで保持する")
    _ = handler

    // 2. Swift 側 O(1) 長さ境界チェック。
    let huge = String(repeating: "a", count: 100_000)
    XCTAssertFalse(BrowserConsoleLog.fitsWithinUTF8Bytes(huge, limit: 128))
    XCTAssertTrue(BrowserConsoleLog.fitsWithinUTF8Bytes("error", limit: 16))
    let guardLog = BrowserConsoleLog(now: { Date(timeIntervalSince1970: 1_800_000_000) })
    guardLog.handleScriptPayload(["kind": "documentStart", "docId": "ok-doc"])
    guardLog.handleScriptPayload([
      "kind": "console", "docId": "ok-doc", "level": huge, "message": "fallback-log",
    ])
    guardLog.handleScriptPayload([
      "kind": "network", "docId": "ok-doc", "transport": huge, "method": "GET", "url": "/x",
      "status": 500,
    ])
    XCTAssertEqual(guardLog.entries.last?.level, .log, "上限超え level は lowercased せず .log へフォールバック")
    XCTAssertTrue(guardLog.networkEntries.isEmpty, "上限超え transport は即拒否する")

    // 3. 実 WKWebView: ネイティブ改ざん耐性・fetch Promise 透過・巨大 TypedArray/Map/Set/引数打ち切り。
    let tamperHTML = """
      <!doctype html><html><body><script>
        window.__tamperOk = false;
        window.__samePromise = false;
        const origPromise = window.fetch("/ok");
        origPromise.then(() => { window.__samePromise = true; });
        performance.now = () => { throw new Error("tampered-perf"); };
        WeakMap.prototype.get = () => { throw new Error("tampered-wm"); };
        EventTarget.prototype.addEventListener = () => { throw new Error("tampered-ael"); };
        delete window.webkit.messageHandlers;
        console.log("after-tamper");
        const xhr = new XMLHttpRequest();
        xhr.open("GET", "/ok");
        xhr.onload = () => { window.__tamperOk = true; };
        xhr.send();
      </script></body></html>
      """
    let dosHTML = """
      <!doctype html><html><body><script>
        const bigTyped = new Uint8Array(2000000);
        bigTyped[0] = 7; bigTyped[1] = 9;
        const bigMap = new Map();
        const bigSet = new Set();
        for (let i = 0; i < 5000; i++) { bigMap.set(i, i); bigSet.add(i); }
        console.log(bigTyped);
        console.log(bigMap);
        console.log(bigSet);
        console.log(...Array.from({ length: 120 }, (_, i) => "arg" + i));
        window.__dosDone = true;
      </script></body></html>
      """
    let server = try LocalLoopbackHTTPServer(responses: [
      "/tamper": .html(tamperHTML),
      "/dos": .html(dosHTML),
      "/ok": .response(status: "200 OK", contentType: "text/plain", body: Data("ok".utf8)),
    ])
    defer { server.stop() }

    let runtime = makeRuntime()
    defer { runtime.invalidate() }
    loadAndWait(runtime, url: server.url(for: "/tamper"))
    pumpMain(
      until: {
        self.evalBool(runtime.webView, "window.__tamperOk && window.__samePromise")
          && runtime.consoleLog.entries.contains { $0.message == "after-tamper" }
          && runtime.consoleLog.networkEntries.contains { $0.transport == "xhr" && $0.status == 200 }
      }, timeout: 6, "ネイティブ改ざん・messageHandlers 削除後もページと収集が壊れない")

    loadAndWait(runtime, url: server.url(for: "/dos"))
    pumpMain(
      until: {
        self.evalBool(runtime.webView, "window.__dosDone")
          && runtime.consoleLog.entries.count >= 4
      }, timeout: 6, "巨大 TypedArray / Map / Set / 120 引数 console.log が高速に打ち切り記録される")
    let messages = runtime.consoleLog.entries.map(\.message)
    XCTAssertTrue(messages.contains { $0.hasPrefix("Uint8Array(2000000) [7, 9,") })
    XCTAssertTrue(messages.contains { $0.hasPrefix("Map(5000) {") && $0.contains("… +4980") })
    XCTAssertTrue(messages.contains { $0.hasPrefix("Set(5000) {") && $0.contains("… +4980") })
    XCTAssertTrue(messages.contains { $0.contains("arg63") && !$0.contains("arg100") })
  }
}
