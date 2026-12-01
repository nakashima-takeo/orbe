import OrbeTestSupport
import WebKit
import XCTest

@testable import Orbe

/// BFCache 復元で `document.visibilityState === "visible"` の `visibilitychange` を発火させるための
/// 非表示・画面外配置フェイク窓（実表示や `orderFront` は一切行わず `ScreenIsolation` を満たす）。
private final class VisibleOcclusionWindowFake: NSWindow {
  override var occlusionState: NSWindow.OcclusionState { .visible }
  override var isVisible: Bool { true }
}

/// Console / Network 収集の 2 周目回帰契約——`XMLHttpRequest` の `onload` / `onreadystatechange` 内
/// 同期再利用（1 件目非消失・2 件目偽ネットワークエラー／赤バッジ非誤点灯）、PSON 想定の異オリジン
/// `senderOrigin` 全 `kind` 拒否、および BFCache 復元時 `visibilitychange` 先着ログ収集を守る。
extension BrowserConsoleLogTests {
  private static let xhrSyncReuseHTML = """
    <!doctype html><html><body><script>
      window.__loadReuseDone = false;
      window.__rscReuseDone = false;
      window.__errReuseDone = false;
      const x1 = new XMLHttpRequest();
      x1.open("GET", "/sync-load-1");
      x1.onload = () => {
        x1.onload = () => { window.__loadReuseDone = true; };
        x1.open("GET", "/sync-load-2");
        x1.send();
      };
      x1.send();

      const x2 = new XMLHttpRequest();
      let step = 0;
      x2.open("GET", "/sync-rsc-1");
      x2.onreadystatechange = () => {
        if (x2.readyState === 4 && step === 0) {
          step = 1;
          x2.open("GET", "/sync-rsc-2");
          x2.send();
        } else if (x2.readyState === 4 && step === 1) {
          window.__rscReuseDone = true;
        }
      };
      x2.send();
    </script></body></html>
    """

  /// `setTimeout` を挟まない `onload` / `onreadystatechange` 内での同一 XHR 同期再利用で、
  /// 1 件目・2 件目とも正常ステータスで記録され赤バッジが誤点灯せず、1 件目 5xx も取りこぼさないことを守る。
  func testRealWebViewXHRSyncReuseInOnloadAndOnReadyStateChange() throws {
    let server = try LocalLoopbackHTTPServer(responses: [
      "/page": .html(Self.xhrSyncReuseHTML),
      "/sync-load-1": .response(status: "200 OK", contentType: "text/plain", body: Data("1".utf8)),
      "/sync-load-2": .response(status: "200 OK", contentType: "text/plain", body: Data("2".utf8)),
      "/sync-rsc-1": .response(status: "200 OK", contentType: "text/plain", body: Data("3".utf8)),
      "/sync-rsc-2": .response(status: "200 OK", contentType: "text/plain", body: Data("4".utf8)),
      "/sync-500": .response(
        status: "500 Internal Server Error", contentType: "text/plain", body: Data()),
      "/sync-after-500": .response(
        status: "200 OK", contentType: "text/plain", body: Data("ok".utf8)),
      "/sync-hang": .hang,
      "/sync-after-timeout": .response(
        status: "200 OK", contentType: "text/plain", body: Data("ok".utf8)),
      "/sync-after-abort": .response(
        status: "200 OK", contentType: "text/plain", body: Data("ok".utf8)),
    ])
    defer { server.stop() }

    let runtime = makeRuntime()
    defer { runtime.invalidate() }
    loadAndWait(runtime, url: server.url(for: "/page"))
    pumpMain(
      until: {
        self.evalBool(runtime.webView, "window.__loadReuseDone && window.__rscReuseDone")
          && runtime.consoleLog.networkEntries.count >= 4
      }, timeout: 6, "onload / onreadystatechange 同期再利用の 4 件が完了する")

    let firstFour = runtime.consoleLog.networkEntries
    XCTAssertEqual(
      Set(firstFour.map(\.url)),
      ["/sync-load-1", "/sync-load-2", "/sync-rsc-1", "/sync-rsc-2"])
    XCTAssertTrue(
      firstFour.allSatisfy { $0.transport == "xhr" && $0.status == 200 && !$0.isFailureError },
      "同期再利用でも 1 件目消失や 2 件目の偽 status:0 エラーが起きない")
    XCTAssertEqual(runtime.consoleLog.errorCount, 0, "正常 200 同期再利用で赤バッジを誤点灯させない")

    // 1 件目が 500 の onload 内同期再利用でも 500 と後続 200 の双方を欠落させない。
    runtime.webView.evaluateJavaScript(
      """
      const x3 = new XMLHttpRequest();
      x3.open("GET", "/sync-500");
      x3.onload = () => {
        x3.onload = () => { window.__errReuseDone = true; };
        x3.open("GET", "/sync-after-500");
        x3.send();
      };
      x3.send();
      """, completionHandler: nil)
    pumpMain(
      until: {
        self.evalBool(runtime.webView, "window.__errReuseDone")
          && runtime.consoleLog.networkEntries.count >= 6
      }, timeout: 6, "500→200 の onload 同期再利用が完了する")
    XCTAssertTrue(
      runtime.consoleLog.networkEntries.contains { $0.url == "/sync-500" && $0.status == 500 })
    XCTAssertTrue(
      runtime.consoleLog.networkEntries.contains {
        $0.url == "/sync-after-500" && $0.status == 200
      })
    XCTAssertEqual(runtime.consoleLog.errorCount, 1)

    try assertXHRFailureSyncReuse(runtime: runtime)
  }

  /// PSON 遷移後の旧プロセス遅延メッセージを想定し、異オリジン `senderOrigin` からの全 `kind`
  /// （`documentStart` / `console` / `network`）を HTML・非スクリプト遷移先の双方で拒否する。
  func testCrossOriginSenderRejectedForAllKindsAndRealPSONPageHideBlocked() throws {
    assertUnitCrossOriginSenderRejectedAcrossAllKinds()
    assertPSONPendingDocumentStartBlocksStaleCommittedOrigin()

    let evilHTML = """
      <!doctype html><html><body><script>
        window.addEventListener("pagehide", () => {
          const h = window.webkit && window.webkit.messageHandlers
            && window.webkit.messageHandlers["\(BrowserConsoleLog.messageHandlerName)"];
          if (!h) return;
          h.postMessage({ kind: "documentStart", docId: "pson-spoof-doc", url: location.href });
          h.postMessage({ kind: "console", docId: "pson-spoof-doc", level: "error", message: "pson-spoof-err" });
          h.postMessage({ kind: "network", docId: "pson-spoof-doc", transport: "fetch",
            method: "GET", url: "/pson-spoof", status: 500, statusText: "Err", durationMs: 1 });
        });
        console.log("evil-ready");
      </script></body></html>
      """
    let server = try LocalLoopbackHTTPServer(responses: [
      "/evil": .html(evilHTML),
      "/victim": .html("<!doctype html><body><script>console.log('victim-ok');</script></body>"),
      "/plain": .response(
        status: "200 OK", contentType: "text/plain; charset=utf-8", body: Data("plain".utf8)),
    ])
    defer { server.stop() }

    let runtime = makeRuntime()
    defer { runtime.invalidate() }
    let evilURL = server.url(for: "/evil")
    let victimURL = URL(string: "http://localhost:\(server.port)/victim")!
    let plainURL = URL(string: "http://localhost:\(server.port)/plain")!

    // 1. 127.0.0.1 → localhost (HTML) クロスサイト遷移: 旧 pagehide 偽送信で遷移先ログが消去・汚染されない。
    loadAndWait(runtime, url: evilURL)
    pumpMain(
      until: { runtime.consoleLog.entries.contains { $0.message == "evil-ready" } }, timeout: 5,
      "遷移元ページのログ確認")
    loadAndWait(runtime, url: victimURL)
    pumpMain(
      until: { runtime.consoleLog.entries.contains { $0.message == "victim-ok" } }, timeout: 5,
      "遷移先 HTML の正規ログ確認")
    XCTAssertTrue(
      holds(for: 0.2) {
        runtime.consoleLog.entries.contains { $0.message == "victim-ok" }
          && !runtime.consoleLog.entries.contains { $0.message == "pson-spoof-err" }
          && runtime.consoleLog.networkEntries.isEmpty
          && runtime.consoleLog.errorCount == 0
      }, "クロスサイト PSON 遷移先の HTML で旧 pagehide 偽メッセージが受理されない")

    // 2. 127.0.0.1 → localhost (text/plain): 非スクリプト遷移先でも旧 pagehide 偽メッセージを受理しない。
    loadAndWait(runtime, url: evilURL)
    loadAndWait(runtime, url: plainURL)
    XCTAssertTrue(
      holds(for: 0.2) {
        runtime.consoleLog.entries.isEmpty && runtime.consoleLog.networkEntries.isEmpty
          && runtime.consoleLog.errorCount == 0
      }, "クロスサイト PSON 遷移先の text/plain でも旧 pagehide 偽メッセージが受理されない")
  }

  private static let bfcacheVisibilityHTML = """
    <!doctype html><html><body><script>
      window.__leftForBFCache = false;
      window.__restoredCount = 0;
      window.__visBeforePageshow = false;
      let sawVisOnRestore = false;
      window.addEventListener("pagehide", (ev) => {
        if (ev.persisted) window.__leftForBFCache = true;
      });
      window.addEventListener("visibilitychange", () => {
        if (window.__leftForBFCache && document.visibilityState === "visible") {
          console.log("bf-win-vis-capture");
        }
      }, true);
      document.addEventListener("visibilitychange", () => {
        if (window.__leftForBFCache && document.visibilityState === "visible") {
          sawVisOnRestore = true;
          console.log("bf-vis-log");
          console.error("bf-vis-err");
          fetch("/bf-vis-ok");
        }
      });
      window.addEventListener("pageshow", (ev) => {
        if (ev.persisted) {
          window.__restoredCount += 1;
          window.__visBeforePageshow = sawVisOnRestore;
          console.log("bf-pageshow-log");
        }
      });
    </script></body></html>
    """

  /// BFCache 復元時に `pageshow` より先行発火する `visibilitychange` 内の `console.*` と `fetch` が
  /// 引退済み `docId` で破棄されず収集されることを実 `WKWebView` で守る。
  func testRealWebViewCollectsLogsAndFetchFromBFCacheVisibilityChange() throws {
    let server = try LocalLoopbackHTTPServer(responses: [
      "/bf-a": .html(Self.bfcacheVisibilityHTML),
      "/bf-b": .html("<!doctype html><body><p>B</p></body>"),
      "/bf-vis-ok": .response(status: "200 OK", contentType: "text/plain", body: Data("ok".utf8)),
    ])
    defer { server.stop() }

    let runtime = makeRuntime()
    defer { runtime.invalidate() }
    let size = NSSize(width: 480, height: 320)
    let window = holdUntilTestEnds(
      VisibleOcclusionWindowFake(
        contentRect: NSRect(origin: Self.offscreenOrigin, size: size),
        styleMask: [.borderless], backing: .buffered, defer: false))
    let container = NSView(frame: NSRect(origin: .zero, size: size))
    runtime.webView.frame = container.bounds
    container.addSubview(runtime.webView)
    window.contentView = container
    container.layoutSubtreeIfNeeded()
    addTeardownBlock { MainActor.assumeIsolated { window.contentView = nil } }

    loadAndWait(runtime, url: server.url(for: "/bf-a"))
    XCTAssertTrue(
      evalBool(runtime.webView, "document.visibilityState === 'visible'"),
      "前提: テスト窓内の文書が visible 状態で BFCache 退避・復元を迎える")
    loadAndWait(runtime, url: server.url(for: "/bf-b"))

    var backFinished = false
    runtime.onNavigationFinish = { backFinished = true }
    runtime.goBack()
    pumpMain(until: { backFinished }, timeout: 5, "BFCache 戻る遷移完了")
    XCTAssertEqual(evalInt(runtime.webView, "window.__restoredCount"), 1, "前提: BFCache から復元")
    XCTAssertTrue(
      evalBool(runtime.webView, "window.__visBeforePageshow"),
      "前提: BFCache 復元で visibilitychange が pageshow より先行発火している")

    pumpMain(
      until: {
        runtime.consoleLog.entries.contains { $0.message == "bf-win-vis-capture" }
          && runtime.consoleLog.entries.contains { $0.message == "bf-vis-log" }
          && runtime.consoleLog.entries.contains { $0.message == "bf-vis-err" }
          && runtime.consoleLog.entries.contains { $0.message == "bf-pageshow-log" }
          && runtime.consoleLog.networkEntries.contains {
            $0.url == "/bf-vis-ok" && $0.status == 200
          }
      }, timeout: 5, "BFCache visibilitychange 先着ログ・fetch と後続 pageshow ログがすべて収集される")
    XCTAssertEqual(runtime.consoleLog.errorCount, 1)
  }

  // MARK: - 補助

  private func assertUnitCrossOriginSenderRejectedAcrossAllKinds() {
    let log = BrowserConsoleLog(now: { Date(timeIntervalSince1970: 1_800_000_000) })
    let victimURL = URL(string: "http://victim.example:8000/page")!
    let plainURL = URL(string: "http://victim.example:8000/plain.txt")!
    let victimOrigin = BrowserConsoleLog.OriginKey(
      scheme: "http", host: "victim.example", port: 8000)
    let evilOrigin = BrowserConsoleLog.OriginKey(scheme: "http", host: "evil.example", port: 8000)

    log.handleDidCommit(url: victimURL)
    log.handleScriptPayload(
      ["kind": "documentStart", "docId": "doc-victim", "url": victimURL.absoluteString],
      senderOrigin: victimOrigin, webViewOrigin: victimOrigin, frameURL: victimURL)
    log.handleScriptPayload(
      ["kind": "console", "docId": "doc-victim", "level": "log", "message": "legit-1"],
      senderOrigin: victimOrigin, webViewOrigin: victimOrigin, frameURL: victimURL)

    // HTML 遷移先で異オリジンから未使用 docId の全 kind を送っても完全拒否し、正規収集も壊さない。
    log.handleScriptPayload(
      ["kind": "documentStart", "docId": "pson-1", "url": victimURL.absoluteString],
      senderOrigin: evilOrigin, webViewOrigin: victimOrigin)
    log.handleScriptPayload(
      ["kind": "console", "docId": "pson-1", "level": "error", "message": "spoof-c"],
      senderOrigin: evilOrigin, webViewOrigin: victimOrigin)
    log.handleScriptPayload(
      [
        "kind": "network", "docId": "pson-1", "transport": "fetch",
        "method": "GET", "url": "/spoof", "status": 500, "statusText": "Err", "durationMs": 1,
      ], senderOrigin: evilOrigin, webViewOrigin: victimOrigin)
    XCTAssertEqual(log.entries.map(\.message), ["legit-1"])
    XCTAssertTrue(log.networkEntries.isEmpty)
    XCTAssertEqual(log.errorCount, 0)

    log.handleScriptPayload(
      ["kind": "console", "docId": "doc-victim", "level": "log", "message": "legit-2"],
      senderOrigin: victimOrigin, webViewOrigin: victimOrigin, frameURL: victimURL)
    XCTAssertEqual(log.entries.map(\.message), ["legit-1", "legit-2"])

    // 非スクリプト遷移先（activeDocId == nil）でも異オリジン全 kind を拒否する。
    log.handleDidCommit(url: plainURL)
    log.handleScriptPayload(
      ["kind": "documentStart", "docId": "pson-2", "url": plainURL.absoluteString],
      senderOrigin: evilOrigin, webViewOrigin: victimOrigin)
    log.handleScriptPayload(
      ["kind": "console", "docId": "pson-2", "level": "error", "message": "spoof-plain"],
      senderOrigin: evilOrigin, webViewOrigin: victimOrigin)
    log.handleScriptPayload(
      [
        "kind": "network", "docId": "pson-2", "transport": "xhr",
        "method": "GET", "url": "/spoof-plain", "status": 500, "statusText": "Err", "durationMs": 1,
      ], senderOrigin: evilOrigin, webViewOrigin: victimOrigin)
    XCTAssertTrue(log.entries.isEmpty)
    XCTAssertTrue(log.networkEntries.isEmpty)
    XCTAssertEqual(log.errorCount, 0)
  }

  private func assertPSONPendingDocumentStartBlocksStaleCommittedOrigin() {
    let log = BrowserConsoleLog(now: { Date(timeIntervalSince1970: 1_800_000_000) })
    let evilURL = URL(string: "http://evil.example:8000/page")!
    let victimURL = URL(string: "http://victim.example:8000/page")!
    let evilOrigin = BrowserConsoleLog.OriginKey(scheme: "http", host: "evil.example", port: 8000)
    let victimOrigin = BrowserConsoleLog.OriginKey(
      scheme: "http", host: "victim.example", port: 8000)

    log.handleDidCommit(url: evilURL)
    log.handleScriptPayload(
      ["kind": "documentStart", "docId": "doc-evil", "url": evilURL.absoluteString],
      senderOrigin: evilOrigin, webViewOrigin: evilOrigin, frameURL: evilURL)

    // PSON 遷移で新文書 victim の documentStart が didCommit より先着した窓。
    log.handleScriptPayload(
      ["kind": "documentStart", "docId": "doc-victim", "url": victimURL.absoluteString],
      senderOrigin: victimOrigin, webViewOrigin: victimOrigin, frameURL: victimURL)
    // 旧プロセス evil からの遅延 documentStart は遮断され、doc-victim を引退させない。
    log.handleScriptPayload(
      ["kind": "documentStart", "docId": "evil-late", "url": evilURL.absoluteString],
      senderOrigin: evilOrigin, webViewOrigin: victimOrigin, frameURL: evilURL)

    log.handleDidCommit(url: victimURL)
    log.handleScriptPayload(
      ["kind": "console", "docId": "doc-victim", "level": "log", "message": "victim-alive"],
      senderOrigin: victimOrigin, webViewOrigin: victimOrigin, frameURL: victimURL)
    XCTAssertEqual(log.entries.map(\.message), ["victim-alive"])
  }

  private func assertXHRFailureSyncReuse(runtime: BrowserTabRuntime) throws {
    let closedPort = try LocalLoopbackHTTPServer.reserveClosedPort()
    let refusedURL = "http://127.0.0.1:\(closedPort)/sync-net-err"

    runtime.consoleLog.clear()
    runtime.webView.evaluateJavaScript(
      """
      window.__failReuseDone = 0;
      window.__xeErrorReused = false;
      const onDone = () => { window.__failReuseDone += 1; };
      const xt = new XMLHttpRequest();
      let xtStep = 0;
      xt.timeout = 80;
      xt.onreadystatechange = () => {
        if (xt.readyState === 4 && xtStep === 0) {
          xtStep = 1; xt.timeout = 0;
          xt.open("GET", "/sync-after-timeout"); xt.send();
        } else if (xt.readyState === 4 && xtStep === 1) { onDone(); }
      };
      xt.open("GET", "/sync-hang"); xt.send();
      const xe = new XMLHttpRequest();
      xe.onerror = () => {
        xe.onerror = null;
        window.__xeErrorReused = true;
        xe.open("GET", "/sync-after-timeout"); xe.send();
      };
      xe.open("GET", "\(refusedURL)"); xe.send();
      const xa = new XMLHttpRequest();
      xa.onabort = () => {
        xa.onabort = null;
        xa.onload = onDone; xa.open("GET", "/sync-after-abort"); xa.send();
      };
      xa.open("GET", "/sync-hang"); xa.send(); xa.abort();
      """, completionHandler: nil)
    pumpMain(
      until: {
        self.evalInt(runtime.webView, "window.__failReuseDone") == 2
          && self.evalBool(runtime.webView, "window.__xeErrorReused")
          && runtime.consoleLog.networkEntries.count >= 5
      }, timeout: 6, "通信失敗・タイムアウト・中断直後の同期再利用ログがすべて記録される")

    let net = runtime.consoleLog.networkEntries
    XCTAssertTrue(
      net.contains { $0.url == "/sync-hang" && $0.status == 0 && $0.statusText == "Timeout" })
    XCTAssertTrue(
      net.contains { $0.url == refusedURL && $0.status == 0 && $0.statusText == "Network error" })
    XCTAssertTrue(net.contains { $0.url == "/sync-hang" && $0.status == 0 && $0.aborted })
    XCTAssertTrue(net.contains { $0.url == "/sync-after-timeout" && $0.status == 200 })
    XCTAssertTrue(net.contains { $0.url == "/sync-after-abort" && $0.status == 200 })
    XCTAssertEqual(runtime.consoleLog.errorCount, 2, "タイムアウト・通信失敗の 2 件が赤エラーバッジへ加算される")
  }
}
