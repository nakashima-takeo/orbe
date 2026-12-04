import Foundation
import OrbeTestSupport
import WebKit
import XCTest

@testable import Orbe

/// Console / Network の追加防御契約——合成ライフサイクルイベント拒否、
/// 全 `kind` ブリッジトークン検証と `Object.prototype` 窃取耐性、サニタイズ順序と資格情報剥離、
/// `fetch` フックの未処理拒否／0 引数／getter 1 回読取／`Promise` 改ざん耐性、
/// getter 非起動フォーマッタ、および独立トークンバケットのレート制限を守る。
extension BrowserConsoleLogTests {
  /// ページ側 JS が発火した非信頼（`isTrusted === false`）合成 `pageshow` / `pagehide` /
  /// `visibilitychange` が `bfcacheRestore` 偽送や後続非スクリプト遷移クリア抑止を起こさないことを守る。
  func testSyntheticLifecycleEventsDoNotSpoofBFCacheRestoreOrSuppressDidCommitClear() throws {
    let html = """
      <!doctype html><html><body><script>
        console.log("before-synth");
        window.dispatchEvent(new PageTransitionEvent("pageshow", { persisted: true }));
        window.dispatchEvent(new PageTransitionEvent("pagehide", { persisted: true }));
        document.dispatchEvent(new Event("visibilitychange"));
        window.dispatchEvent(new Event("visibilitychange"));
        window.__synthDone = true;
      </script></body></html>
      """
    let server = try LocalLoopbackHTTPServer(responses: [
      "/page": .html(html),
      "/plain.txt": .response(
        status: "200 OK", contentType: "text/plain; charset=utf-8", body: Data("plain".utf8)),
    ])
    defer { server.stop() }

    let runtime = makeRuntime()
    defer { runtime.invalidate() }
    loadAndWait(runtime, url: server.url(for: "/page"))
    pumpMain(
      until: {
        self.evalBool(runtime.webView, "window.__synthDone === true")
          && runtime.consoleLog.entries.contains { $0.message == "before-synth" }
      }, timeout: 5, "合成イベント発火後も正規ログが消去されずに残る")
    XCTAssertTrue(
      holds(for: 0.15) {
        runtime.consoleLog.entries.contains { $0.message == "before-synth" }
      }, "非信頼 pageshow/pagehide/visibilitychange で bfcacheRestore によるログ消去が起きない")

    loadAndWait(runtime, url: server.url(for: "/plain.txt"))
    XCTAssertTrue(runtime.consoleLog.entries.isEmpty, "後続の非スクリプト文書遷移で確実にクリアされる")
  }

  /// 全 4 `kind` での `bridgeToken` 検証、`dict["url"]` UTF-8 16,384 バイト上限拒否、
  /// および `Object.prototype.token` setter によるトークン窃取不能を守る。
  func testBridgeTokenEnforcementPrototypePollutionSafetyAndOversizedURLRejection() throws {
    let log = BrowserConsoleLog(now: { Date(timeIntervalSince1970: 1_800_000_000) })
    let validURL = URL(string: "http://127.0.0.1:8080/a")!
    let origin = BrowserConsoleLog.OriginKey(scheme: "http", host: "127.0.0.1", port: 8080)
    log.handleDidCommit(url: validURL)

    // 1. トークン欠落・不一致・非文字列・上限超過は全 4 kind で拒否され、既存ログの消去も汚染も起こさない。
    let tok = log.bridgeToken
    log.handleScriptPayload(
      [
        "kind": "documentStart", "token": tok, "docId": "legit-doc", "url": validURL.absoluteString,
      ],
      senderOrigin: origin, webViewOrigin: origin, frameURL: validURL)
    log.handleScriptPayload(
      [
        "kind": "console", "token": tok, "docId": "legit-doc", "level": "log", "message": "keep-me",
      ],
      senderOrigin: origin, webViewOrigin: origin, frameURL: validURL)
    let badTokens: [Any?] = [nil, "wrong", 123, String(repeating: "t", count: 65)]
    for (idx, bad) in badTokens.enumerated() {
      for kind in ["documentStart", "bfcacheRestore", "console", "network"] {
        let docId =
          (kind == "console" || kind == "network") ? "legit-doc" : "bad-\(idx)-\(kind)"
        var payload: [String: Any] = [
          "kind": kind, "docId": docId, "level": "error", "message": "spoof",
          "transport": "fetch", "method": "GET", "url": validURL.absoluteString, "status": 500,
        ]
        if let bad { payload["token"] = bad }
        log.handleScriptPayload(
          payload, senderOrigin: origin, webViewOrigin: origin, frameURL: validURL)
      }
    }
    XCTAssertEqual(log.entries.map(\.message), ["keep-me"])
    XCTAssertTrue(log.networkEntries.isEmpty)
    XCTAssertEqual(log.errorCount, 0)

    // 2. dict["url"] UTF-8 16,384 バイト上限（境界ちょうど受理、+1 で拒否）。
    let prefix = "http://127.0.0.1:8080/"
    let exact =
      prefix + String(repeating: "x", count: BrowserConsoleLog.maxURLUTF8Bytes - prefix.utf8.count)
    let over = exact + "y"
    XCTAssertNotNil(BrowserConsoleLog.boundedURL(from: exact))
    XCTAssertNil(BrowserConsoleLog.boundedURL(from: over))

    // 3. 実 WKWebView で Object.prototype.token setter を仕込んでも bridgeToken が窃取されない。
    try assertObjectPrototypeTokenSetterCannotStealBridgeToken()
  }

  private func assertObjectPrototypeTokenSetterCannotStealBridgeToken() throws {
    let probeHTML = """
      <!doctype html><html><body><script>
        Object.defineProperty(Object.prototype, "token", {
          configurable: true,
          set(v) { window.__stolenToken = v; }
        });
        console.log("token-safe-log");
        fetch("/ok").then(() => { window.__tokenFetchDone = true; });
      </script></body></html>
      """
    let server = try LocalLoopbackHTTPServer(responses: [
      "/probe": .html(probeHTML),
      "/ok": .response(status: "200 OK", contentType: "text/plain", body: Data("ok".utf8)),
    ])
    defer { server.stop() }
    let runtime = makeRuntime()
    defer { runtime.invalidate() }
    loadAndWait(runtime, url: server.url(for: "/probe"))
    pumpMain(
      until: {
        self.evalBool(runtime.webView, "window.__tokenFetchDone === true")
          && runtime.consoleLog.entries.contains { $0.message == "token-safe-log" }
          && runtime.consoleLog.networkEntries.contains { $0.url == "/ok" }
      }, timeout: 5, "Object.prototype.token 汚染下でも正規収集が完走する")
    XCTAssertTrue(
      evalBool(runtime.webView, "typeof window.__stolenToken === 'undefined'"),
      "Object.prototype.token setter で bridgeToken を窃取できない")
  }

  /// `BrowserTextSanitizer` の制御文字先行除去・URL 資格情報剥離・`:line:col` 保全、
  /// および `recordNetworkPayload` / `recordConsolePayload` での先行サニタイズを守る。
  func testSanitizerStripsControlCharsBeforeTruncationAndRemovesURLCredentials() {
    XCTAssertEqual(
      BrowserTextSanitizer.sanitizeURLString("https://user:secret@example.com/p?a=1", limit: 256),
      "https://example.com/p?a=1")
    XCTAssertEqual(
      BrowserTextSanitizer.sanitizeURLString(
        "https://innocent.example\n@evil.example/steal", limit: 256),
      "https://evil.example/steal",
      "改行を先に除去してから URL 資格情報を剥離する")
    XCTAssertEqual(
      BrowserTextSanitizer.sanitizeConsoleSource(
        "https://user:pass@example.com/app.js:42:7", limit: 256),
      "https://example.com/app.js:42:7",
      "末尾 :line:col を保全したままソース URL の資格情報を剥離する")

    let log = BrowserConsoleLog(now: { Date(timeIntervalSince1970: 1_800_000_000) })
    let tok = log.bridgeToken
    log.handleScriptPayload(["kind": "documentStart", "token": tok, "docId": "san-doc"])
    log.handleScriptPayload([
      "kind": "network", "token": tok, "docId": "san-doc", "transport": "fetch",
      "method": String(repeating: "\n\t", count: 20) + "post",
      "url": "https://alice:pw@example.com/api\n/v1",
      "status": 200, "statusText": "OK\n\tline", "durationMs": 5,
    ])
    XCTAssertEqual(log.networkEntries.first?.method, "POST", "先頭の改行・タブを除去してから 32 文字上限を適用する")
    XCTAssertEqual(log.networkEntries.first?.url, "https://example.com/api/v1")
    XCTAssertEqual(log.networkEntries.first?.statusText, "OKline")

    log.handleScriptPayload([
      "kind": "console", "token": tok, "docId": "san-doc", "level": "error", "message": "boom",
      "source": "https://bob:pw@example.com/main.js:12:3\n",
    ])
    XCTAssertEqual(log.entries.last?.source, "https://example.com/main.js:12:3")
  }

  /// `fetch` フックが未捕捉拒否の `unhandledrejection` 伝播・0 引数 `TypeError`・`init` getter 1 回読取・
  /// `Promise` コンストラクタ／`prototype.then` 改ざん耐性をすべて守る。
  func testFetchHookPreservesUnhandledRejectionZeroArgTypeErrorSingleGetterReadAndPromiseTamper()
    throws
  {
    let closedPort = try LocalLoopbackHTTPServer.reserveClosedPort()
    let html = """
      <!doctype html><html><body><script>
        window.__unhandledFired = false;
        window.__zeroArgTypeError = false;
        window.__methodReads = 0;
        window.__signalReads = 0;
        window.__tamperedPromiseOk = false;
        window.addEventListener("unhandledrejection", () => { window.__unhandledFired = true; });
        window.fetch("http://127.0.0.1:\(closedPort)/unhandled");
        window.fetch().catch((err) => { window.__zeroArgTypeError = (err instanceof TypeError); });
        const ctrl = new AbortController();
        const init = {
          get method() { window.__methodReads += 1; return "POST"; },
          get signal() { window.__signalReads += 1; return ctrl.signal; }
        };
        window.fetch("/getter", init).then(() => {
          const savedThen = Promise.prototype.then;
          window.Promise = function() { throw new Error("bad-ctor"); };
          Promise.prototype.then = function() { throw new Error("bad-then"); };
          savedThen.call(window.fetch("/after-promise-tamper"), () => {
            window.__tamperedPromiseOk = true;
          });
        });
      </script></body></html>
      """
    let server = try LocalLoopbackHTTPServer(responses: [
      "/fetch-compat": .html(html),
      "/getter": .response(status: "200 OK", contentType: "text/plain", body: Data("g".utf8)),
      "/after-promise-tamper": .response(
        status: "200 OK", contentType: "text/plain", body: Data("ok".utf8)),
    ])
    defer { server.stop() }

    let runtime = makeRuntime()
    defer { runtime.invalidate() }
    loadAndWait(runtime, url: server.url(for: "/fetch-compat"))
    pumpMain(
      until: {
        self.evalBool(
          runtime.webView,
          "window.__unhandledFired && window.__zeroArgTypeError && window.__tamperedPromiseOk")
          && runtime.consoleLog.entries.contains {
            $0.message.contains("Unhandled Promise Rejection")
          }
          && runtime.consoleLog.networkEntries.contains { $0.url == "/after-promise-tamper" }
      }, timeout: 6, "fetch 互換性 4 条件と収集が完走する")
    XCTAssertEqual(server.requestCount(for: "/undefined"), 0, "0 引数 fetch() で /undefined へ送信しない")
    XCTAssertLessThanOrEqual(
      evalInt(runtime.webView, "window.__methodReads"), 2, "init.method getter をフック側で二重読取しない")
    XCTAssertLessThanOrEqual(
      evalInt(runtime.webView, "window.__signalReads"), 2, "init.signal getter をフック側で二重読取しない")
  }

  /// `console.*` フォーマッタが own getter を起動せず再入無限再帰を防ぎ、ネスト長大文字列を上限内へ収める。
  func testConsoleFormatterSkipsGettersPreventsReentryAndCapsNestedStrings() throws {
    let html = """
      <!doctype html><html><body><script>
        window.__getterCalls = 0;
        const trap = {};
        Object.defineProperty(trap, "onlyGet", {
          enumerable: true,
          get() { window.__getterCalls += 1; console.log(trap); return "bad"; }
        });
        Object.defineProperty(trap, "onlySet", { enumerable: true, set(_) {} });
        Object.defineProperty(trap, "both", {
          enumerable: true,
          get() { window.__getterCalls += 1; return 1; },
          set(_) {}
        });
        const arr = [];
        // ネイティブ console.log(arr) の Array.prototype.toString() による要素読取を除外し、
        // フォーマッタ自身が配列要素 getter を起動しないことだけを純粋に測る。
        Object.defineProperty(arr, "toString", { value: () => "arr" });
        Object.defineProperty(arr, 0, {
          enumerable: true,
          get() { window.__getterCalls += 1; return "arr-bad"; }
        });
        console.log(trap);
        console.log(arr);
        console.log({ big: "z".repeat(100000) });
        window.__fmtDone = true;
      </script></body></html>
      """
    let server = try LocalLoopbackHTTPServer(responses: ["/fmt": .html(html)])
    defer { server.stop() }
    let runtime = makeRuntime()
    defer { runtime.invalidate() }
    loadAndWait(runtime, url: server.url(for: "/fmt"))
    pumpMain(
      until: {
        self.evalBool(runtime.webView, "window.__fmtDone === true")
          && runtime.consoleLog.entries.count >= 3
      }, timeout: 5, "getter 非起動・長大ネスト文字列ログが収集される")
    XCTAssertEqual(
      evalInt(runtime.webView, "window.__getterCalls"), 0, "フォーマッタは getter を一切起動しない")
    let objLog = runtime.consoleLog.entries[0].message
    XCTAssertTrue(objLog.contains("onlyGet: [Getter]"))
    XCTAssertTrue(objLog.contains("onlySet: [Setter]"))
    XCTAssertTrue(objLog.contains("both: [Getter/Setter]"))
    XCTAssertEqual(runtime.consoleLog.entries[1].message, "[[Getter]]")
    let bigLog = runtime.consoleLog.entries[2].message
    XCTAssertLessThanOrEqual(bigLog.count, BrowserConsoleLog.maxMessageLength)
    XCTAssertTrue(bigLog.hasPrefix("{ big: \"zzzz"))
  }

  /// `BrowserConsoleRateBucket` による 600 バースト／200 件/秒補充、Console・Network のバケット独立性、
  /// および `documentStart` / `bfcacheRestore` のレート制限バイパスを守る。
  func testRateBucketLimitsConsoleAndNetworkIndependentlyWhileLifecycleBypasses() {
    var clock = Date(timeIntervalSince1970: 1_800_000_000)
    let log = BrowserConsoleLog(now: { clock })
    let tok = log.bridgeToken
    log.handleScriptPayload(["kind": "documentStart", "token": tok, "docId": "rate-1"])

    // 1. Console バケット: 600 件受理・601 件目ドロップ。
    for i in 0..<605 {
      log.handleScriptPayload([
        "kind": "console", "token": tok, "docId": "rate-1", "level": "error", "message": "e\(i)",
      ])
    }
    XCTAssertEqual(log.errorCount, 600, "Console バケットはバースト上限 600 件で打ち切る")

    // 2. Network バケットは独立して 600 件受理・601 件目ドロップ。
    for i in 0..<605 {
      log.handleScriptPayload([
        "kind": "network", "token": tok, "docId": "rate-1", "transport": "fetch",
        "method": "GET", "url": "/n\(i)", "status": 200, "statusText": "OK", "durationMs": 1,
      ])
    }
    XCTAssertEqual(log.networkEntries.last?.url, "/n599", "Network 独立バケットも 600 件目で打ち切る")

    // 3. 0.5 秒経過で 100 トークン補充（200/s * 0.5s）。
    clock = clock.addingTimeInterval(0.5)
    for i in 0..<110 {
      log.handleScriptPayload([
        "kind": "console", "token": tok, "docId": "rate-1", "level": "error", "message": "r\(i)",
      ])
    }
    XCTAssertEqual(log.errorCount, 700, "0.5 秒経過で 100 件分だけ補充される")

    // 4. 両バケット空の状態でも documentStart / bfcacheRestore はバイパス受理される。
    log.handleScriptPayload(["kind": "bfcacheRestore", "token": tok, "docId": "rate-bf"])
    XCTAssertEqual(log.errorCount, 0, "バケット枯渇中でも bfcacheRestore はバイパス受理される")
    log.handleScriptPayload(["kind": "documentStart", "token": tok, "docId": "rate-2"])
    XCTAssertTrue(log.entries.isEmpty && log.networkEntries.isEmpty)
  }
}
