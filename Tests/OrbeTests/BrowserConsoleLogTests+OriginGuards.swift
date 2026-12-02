import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `BrowserConsoleLog.handleScriptPayload` のオリジン境界契約——異オリジン全 `kind` 拒否、
/// `committedOrigin != webViewOrigin` での新文書 `documentStart` 先着許容、PSON 先着窓での旧オリジン遮断、
/// 初回コミット前（`committedOrigin == nil && webViewOrigin != nil`）の異オリジン拒否、
/// および `dict["url"]` 詐称に対する `frameURL` 優先を守る。
extension BrowserConsoleLogTests {
  func testHandleScriptPayloadOriginIsolationWebViewOriginAndFrameURLPriority() {
    assertUnitCrossOriginSenderRejectedAcrossAllKinds()
    assertPSONPendingDocumentStartBlocksStaleCommittedOrigin()
    assertWebViewOriginIndependentAcceptanceAndPreCommitRejection()
    assertFrameURLTakesPrecedenceOverPayloadURL()
  }

  // MARK: - 補助

  private func assertUnitCrossOriginSenderRejectedAcrossAllKinds() {
    let log = BrowserConsoleLog(now: { Date(timeIntervalSince1970: 1_800_000_000) })
    let victimURL = URL(string: "http://victim.example:8000/page")!
    let plainURL = URL(string: "http://victim.example:8000/plain.txt")!
    let victimOrigin = BrowserConsoleLog.OriginKey(
      scheme: "http", host: "victim.example", port: 8000)
    let evilOrigin = BrowserConsoleLog.OriginKey(scheme: "http", host: "evil.example", port: 8000)

    let tok = log.bridgeToken
    log.handleDidCommit(url: victimURL)
    log.handleScriptPayload(
      [
        "kind": "documentStart", "token": tok, "docId": "doc-victim",
        "url": victimURL.absoluteString,
      ],
      senderOrigin: victimOrigin, webViewOrigin: victimOrigin, frameURL: victimURL)
    log.handleScriptPayload(
      [
        "kind": "console", "token": tok, "docId": "doc-victim", "level": "log",
        "message": "legit-1",
      ],
      senderOrigin: victimOrigin, webViewOrigin: victimOrigin, frameURL: victimURL)

    // HTML 遷移先で異オリジンから未使用 docId の全 kind を送っても完全拒否し、正規収集も壊さない。
    log.handleScriptPayload(
      ["kind": "documentStart", "token": tok, "docId": "pson-1", "url": victimURL.absoluteString],
      senderOrigin: evilOrigin, webViewOrigin: victimOrigin)
    log.handleScriptPayload(
      ["kind": "console", "token": tok, "docId": "pson-1", "level": "error", "message": "spoof-c"],
      senderOrigin: evilOrigin, webViewOrigin: victimOrigin)
    log.handleScriptPayload(
      [
        "kind": "network", "token": tok, "docId": "pson-1", "transport": "fetch",
        "method": "GET", "url": "/spoof", "status": 500, "statusText": "Err", "durationMs": 1,
      ], senderOrigin: evilOrigin, webViewOrigin: victimOrigin)
    XCTAssertEqual(log.entries.map(\.message), ["legit-1"])
    XCTAssertTrue(log.networkEntries.isEmpty)
    XCTAssertEqual(log.errorCount, 0)

    log.handleScriptPayload(
      [
        "kind": "console", "token": tok, "docId": "doc-victim", "level": "log",
        "message": "legit-2",
      ],
      senderOrigin: victimOrigin, webViewOrigin: victimOrigin, frameURL: victimURL)
    XCTAssertEqual(log.entries.map(\.message), ["legit-1", "legit-2"])

    // 非スクリプト遷移先（activeDocId == nil）でも異オリジン全 kind を拒否する。
    log.handleDidCommit(url: plainURL)
    log.handleScriptPayload(
      ["kind": "documentStart", "token": tok, "docId": "pson-2", "url": plainURL.absoluteString],
      senderOrigin: evilOrigin, webViewOrigin: victimOrigin)
    log.handleScriptPayload(
      [
        "kind": "console", "token": tok, "docId": "pson-2", "level": "error",
        "message": "spoof-plain",
      ],
      senderOrigin: evilOrigin, webViewOrigin: victimOrigin)
    log.handleScriptPayload(
      [
        "kind": "network", "token": tok, "docId": "pson-2", "transport": "xhr",
        "method": "GET", "url": "/spoof-plain", "status": 500, "statusText": "Err", "durationMs": 1,
      ], senderOrigin: evilOrigin, webViewOrigin: victimOrigin)
    XCTAssertTrue(log.entries.isEmpty)
    XCTAssertTrue(log.networkEntries.isEmpty)
    XCTAssertEqual(log.errorCount, 0)
  }

  private func assertPSONPendingDocumentStartBlocksStaleCommittedOrigin() {
    let log = BrowserConsoleLog(now: { Date(timeIntervalSince1970: 1_800_000_000) })
    let tok = log.bridgeToken
    let evilURL = URL(string: "http://evil.example:8000/page")!
    let victimURL = URL(string: "http://victim.example:8000/page")!
    let evilOrigin = BrowserConsoleLog.OriginKey(scheme: "http", host: "evil.example", port: 8000)
    let victimOrigin = BrowserConsoleLog.OriginKey(
      scheme: "http", host: "victim.example", port: 8000)

    log.handleDidCommit(url: evilURL)
    log.handleScriptPayload(
      ["kind": "documentStart", "token": tok, "docId": "doc-evil", "url": evilURL.absoluteString],
      senderOrigin: evilOrigin, webViewOrigin: evilOrigin, frameURL: evilURL)

    // PSON 遷移で新文書 victim の documentStart が didCommit より先着した窓。
    log.handleScriptPayload(
      [
        "kind": "documentStart", "token": tok, "docId": "doc-victim",
        "url": victimURL.absoluteString,
      ],
      senderOrigin: victimOrigin, webViewOrigin: victimOrigin, frameURL: victimURL)
    // 旧プロセス evil からの遅延 documentStart は遮断され、doc-victim を引退させない。
    log.handleScriptPayload(
      ["kind": "documentStart", "token": tok, "docId": "evil-late", "url": evilURL.absoluteString],
      senderOrigin: evilOrigin, webViewOrigin: victimOrigin, frameURL: evilURL)

    log.handleDidCommit(url: victimURL)
    log.handleScriptPayload(
      [
        "kind": "console", "token": tok, "docId": "doc-victim", "level": "log",
        "message": "victim-alive",
      ],
      senderOrigin: victimOrigin, webViewOrigin: victimOrigin, frameURL: victimURL)
    XCTAssertEqual(log.entries.map(\.message), ["victim-alive"])
  }

  private func assertWebViewOriginIndependentAcceptanceAndPreCommitRejection() {
    let evilURL = URL(string: "http://evil.example:8000/old")!
    let victimURL = URL(string: "http://victim.example:8000/new")!
    let evilOrigin = BrowserConsoleLog.OriginKey(scheme: "http", host: "evil.example", port: 8000)
    let victimOrigin = BrowserConsoleLog.OriginKey(
      scheme: "http", host: "victim.example", port: 8000)

    // 1. committedOrigin != webViewOrigin: webViewOrigin に一致する新文書 documentStart のみ先着許容。
    let transitionLog = BrowserConsoleLog(now: { Date(timeIntervalSince1970: 1_800_000_000) })
    let tTok = transitionLog.bridgeToken
    transitionLog.handleDidCommit(url: evilURL)
    transitionLog.handleScriptPayload(
      [
        "kind": "documentStart", "token": tTok, "docId": "blocked-before-url-switch",
        "url": victimURL.absoluteString,
      ],
      senderOrigin: victimOrigin, webViewOrigin: evilOrigin, frameURL: victimURL)
    transitionLog.handleScriptPayload(
      [
        "kind": "console", "token": tTok, "docId": "blocked-before-url-switch", "level": "error",
        "message": "no",
      ],
      senderOrigin: victimOrigin, webViewOrigin: evilOrigin, frameURL: victimURL)
    XCTAssertTrue(transitionLog.entries.isEmpty, "webViewOrigin 未切替の異オリジンは拒否する")

    transitionLog.handleScriptPayload(
      [
        "kind": "documentStart", "token": tTok, "docId": "early-victim",
        "url": victimURL.absoluteString,
      ],
      senderOrigin: victimOrigin, webViewOrigin: victimOrigin, frameURL: victimURL)
    transitionLog.handleScriptPayload(
      [
        "kind": "console", "token": tTok, "docId": "early-victim", "level": "error",
        "message": "boot-victim",
      ],
      senderOrigin: victimOrigin, webViewOrigin: victimOrigin, frameURL: victimURL)
    transitionLog.handleDidCommit(url: victimURL)
    XCTAssertEqual(
      transitionLog.entries.map(\.message), ["boot-victim"],
      "committedOrigin != webViewOrigin で先着した新文書ログを didCommit 後も保持する")
    XCTAssertEqual(transitionLog.errorCount, 1)

    // 2. committedOrigin == nil && webViewOrigin != nil: 初回コミット前でも異オリジン全 kind を拒否。
    assertPreCommitOriginRejection(
      evilURL: evilURL, victimURL: victimURL, evilOrigin: evilOrigin, victimOrigin: victimOrigin)
  }

  private func assertPreCommitOriginRejection(
    evilURL: URL, victimURL: URL,
    evilOrigin: BrowserConsoleLog.OriginKey, victimOrigin: BrowserConsoleLog.OriginKey
  ) {
    let preCommitLog = BrowserConsoleLog(now: { Date(timeIntervalSince1970: 1_800_000_000) })
    let pTok = preCommitLog.bridgeToken
    preCommitLog.handleScriptPayload(
      [
        "kind": "documentStart", "token": pTok, "docId": "pre-spoof",
        "url": victimURL.absoluteString,
      ],
      senderOrigin: evilOrigin, webViewOrigin: victimOrigin, frameURL: evilURL)
    preCommitLog.handleScriptPayload(
      [
        "kind": "console", "token": pTok, "docId": "pre-spoof", "level": "error",
        "message": "pre-err",
      ],
      senderOrigin: evilOrigin, webViewOrigin: victimOrigin, frameURL: evilURL)
    preCommitLog.handleScriptPayload(
      [
        "kind": "network", "token": pTok, "docId": "pre-spoof", "transport": "fetch",
        "method": "GET", "url": "/pre", "status": 500, "statusText": "Err", "durationMs": 1,
      ], senderOrigin: evilOrigin, webViewOrigin: victimOrigin, frameURL: evilURL)
    XCTAssertTrue(preCommitLog.entries.isEmpty, "初回コミット前でも webViewOrigin 不一致は拒否する")
    XCTAssertTrue(preCommitLog.networkEntries.isEmpty)
    XCTAssertEqual(preCommitLog.errorCount, 0)

    // 対照: 同一状態で webViewOrigin 一致の senderOrigin は受理される。
    preCommitLog.handleScriptPayload(
      ["kind": "documentStart", "token": pTok, "docId": "pre-ok", "url": victimURL.absoluteString],
      senderOrigin: victimOrigin, webViewOrigin: victimOrigin, frameURL: victimURL)
    preCommitLog.handleScriptPayload(
      [
        "kind": "console", "token": pTok, "docId": "pre-ok", "level": "log",
        "message": "pre-legit",
      ],
      senderOrigin: victimOrigin, webViewOrigin: victimOrigin, frameURL: victimURL)
    XCTAssertEqual(preCommitLog.entries.map(\.message), ["pre-legit"])
  }

  private func assertFrameURLTakesPrecedenceOverPayloadURL() {
    let page1URL = URL(string: "http://victim.example:8000/page1")!
    let page2URL = URL(string: "http://victim.example:8000/page2")!
    let origin = BrowserConsoleLog.OriginKey(scheme: "http", host: "victim.example", port: 8000)

    // 1. dict["url"] が旧 page1 を詐称していても frameURL(page2) を優先し、次文書の先着として保持する。
    let keepLog = BrowserConsoleLog(now: { Date(timeIntervalSince1970: 1_800_000_000) })
    keepLog.handleDidCommit(url: page1URL)
    post(
      keepLog, ["kind": "documentStart", "docId": "doc-next", "url": page1URL.absoluteString],
      sender: origin, webView: origin, frameURL: page2URL)
    post(
      keepLog, ["kind": "console", "docId": "doc-next", "level": "error", "message": "next-boot"],
      sender: origin, webView: origin, frameURL: page2URL)
    keepLog.handleDidCommit(url: page2URL)
    XCTAssertEqual(
      keepLog.entries.map(\.message), ["next-boot"],
      "dict[\"url\"] 詐称より frameURL を優先し、先着した次文書初期エラーを didCommit 後も保持する")
    XCTAssertEqual(keepLog.errorCount, 1)

    // 2. 対照: dict["url"] が別 page2 を詐称していても frameURL(page1) 一致を優先して .idle へ収束し、
    //    続く page2 への非スクリプト遷移では旧ログをクリアする。
    let clearLog = BrowserConsoleLog(now: { Date(timeIntervalSince1970: 1_800_000_000) })
    clearLog.handleDidCommit(url: page1URL)
    post(
      clearLog, ["kind": "documentStart", "docId": "doc-cur", "url": page2URL.absoluteString],
      sender: origin, webView: origin, frameURL: page1URL)
    post(
      clearLog, ["kind": "console", "docId": "doc-cur", "level": "error", "message": "cur-err"],
      sender: origin, webView: origin, frameURL: page1URL)
    clearLog.handleDidCommit(url: page2URL)
    XCTAssertTrue(
      clearLog.entries.isEmpty,
      "frameURL が現文書と一致していれば dict[\"url\"] 詐称で次文書先着へ化けず、次 didCommit でクリアされる")
    XCTAssertEqual(clearLog.errorCount, 0)
  }

  func post(
    _ log: BrowserConsoleLog, _ fields: [String: Any],
    sender: BrowserConsoleLog.OriginKey? = nil,
    webView: BrowserConsoleLog.OriginKey? = nil,
    frameURL: URL? = nil
  ) {
    var payload = fields
    if payload["token"] == nil {
      payload["token"] = log.bridgeToken
    }
    log.handleScriptPayload(
      payload, senderOrigin: sender, webViewOrigin: webView, frameURL: frameURL)
  }

  /// 末尾ドット付き FQDN を別オリジンとして保持すること、および偽 `documentStart` による
  /// 同一オリジン非スクリプト文書へのクリア抑止を正規化 URL 一致で阻止することを守る。
  func testTrailingDotOriginDistinctionAndSpoofedDocumentStartDoesNotSuppressNonScriptClear() {
    let dotted = BrowserConsoleLog.normalizedOrigin(from: URL(string: "https://example.com./a")!)
    let plain = BrowserConsoleLog.normalizedOrigin(from: URL(string: "https://example.com/a")!)
    XCTAssertEqual(dotted?.host, "example.com.", "末尾ドットを保持する")
    XCTAssertEqual(plain?.host, "example.com")
    XCTAssertNotEqual(dotted, plain, "末尾ドットの有無は別オリジンとして区別する")

    let evilURL = URL(string: "http://127.0.0.1:8080/evil")!
    let plainURL = URL(string: "http://127.0.0.1:8080/plain.txt")!
    let origin = BrowserConsoleLog.OriginKey(scheme: "http", host: "127.0.0.1", port: 8080)
    let log = BrowserConsoleLog(now: { Date(timeIntervalSince1970: 1_800_000_000) })

    // 1. /evil が偽 documentStart + エラーを送った直後に同一オリジンの /plain.txt へ遷移。
    log.handleDidCommit(url: evilURL)
    log.handleNavigationSettled()
    post(
      log, ["kind": "documentStart", "docId": "spoof-doc", "url": plainURL.absoluteString],
      sender: origin, webView: origin, frameURL: evilURL)
    post(
      log, ["kind": "console", "docId": "spoof-doc", "level": "error", "message": "spoof-err"],
      sender: origin, webView: origin, frameURL: evilURL)
    XCTAssertEqual(log.errorCount, 1)

    log.handleDidCommit(url: plainURL)
    XCTAssertTrue(log.entries.isEmpty, "URL 不一致の偽 documentStart は次文書のクリアを抑止できない")
    XCTAssertEqual(log.errorCount, 0)

    // 2. 偽 bfcacheRestore（トークン不一致）は既存 docId を乗っ取れず、後続 didCommit のクリアも抑止できない。
    post(
      log, ["kind": "documentStart", "docId": "legit-doc", "url": evilURL.absoluteString],
      sender: origin, webView: origin, frameURL: evilURL)
    post(
      log, ["kind": "console", "docId": "legit-doc", "level": "log", "message": "legit-msg"],
      sender: origin, webView: origin, frameURL: evilURL)
    log.handleDidCommit(url: evilURL)
    log.handleNavigationSettled()

    post(
      log,
      [
        "kind": "bfcacheRestore", "docId": "spoof-bf", "token": "wrong-token",
        "url": plainURL.absoluteString,
      ],
      sender: origin, webView: origin, frameURL: evilURL)
    post(
      log, ["kind": "console", "docId": "spoof-bf", "level": "error", "message": "spoof-bf-err"],
      sender: origin, webView: origin, frameURL: evilURL)
    XCTAssertEqual(log.entries.map(\.message), ["legit-msg"], "偽 bfcacheRestore は既存ログを消去・乗っ取りしない")
    log.handleDidCommit(url: plainURL)
    XCTAssertTrue(log.entries.isEmpty, "偽 bfcacheRestore は次文書のクリアを抑止できない")
    assertNavigationSettledAndBFCachePayloadURLPriority(log: log, evilURL: evilURL, origin: origin)
  }

  private func assertNavigationSettledAndBFCachePayloadURLPriority(
    log: BrowserConsoleLog, evilURL: URL, origin: BrowserConsoleLog.OriginKey
  ) {
    // 3. handleNavigationSettled() が未解決の .documentStartAwaitingCommit を .idle へ収束させる。
    post(
      log, ["kind": "documentStart", "docId": "settled-doc", "url": evilURL.absoluteString],
      sender: origin, webView: origin, frameURL: evilURL)
    post(
      log, ["kind": "console", "docId": "settled-doc", "level": "error", "message": "pre-settle"],
      sender: origin, webView: origin, frameURL: evilURL)
    log.handleNavigationSettled()
    log.handleDidCommit(url: evilURL)
    XCTAssertTrue(
      log.entries.isEmpty,
      "handleNavigationSettled() で .documentStartAwaitingCommit が .idle へ収束し後続 didCommit でクリアされる")
    log.handleNavigationSettled()

    // 4. 正規先着 bfcacheRestore は frameURL ではなく dict["url"]（pushState 後 URL）を優先して照合する。
    let pushedURL = URL(string: "http://127.0.0.1:8080/pushed-state")!
    post(
      log, ["kind": "bfcacheRestore", "docId": "legit-bf", "url": pushedURL.absoluteString],
      sender: origin, webView: origin, frameURL: evilURL)
    post(
      log, ["kind": "console", "docId": "legit-bf", "level": "error", "message": "bf-boot-err"],
      sender: origin, webView: origin, frameURL: evilURL)
    log.handleDidCommit(url: pushedURL)
    XCTAssertEqual(
      log.entries.map(\.message), ["bf-boot-err"],
      "正規先着 bfcacheRestore は dict[\"url\"] 優先で pushState 後 didCommit と一致し初期エラーを保持する")
    XCTAssertEqual(log.errorCount, 1)
  }

  /// 実 `WKWebView` で末尾ドット付き FQDN（`localhost.`）から末尾ドット無し（`localhost`）への遷移時に、
  /// 旧文書の `pagehide` 偽ペイロード送信が `WKSecurityOrigin` の末尾ドット別オリジン隔離で遮断されることを守る。
  func testRealWebViewIsolatesTrailingDotFQDNOriginOnPagehideSpoof() throws {
    let runtime = makeRuntime()
    defer { runtime.invalidate() }
    let token = runtime.consoleLog.bridgeToken
    let evilHTML = """
      <!doctype html><html><body><script>
        window.addEventListener("pagehide", () => {
          try {
            window.webkit.messageHandlers.orbeConsole.postMessage({
              kind: "documentStart", token: "\(token)", docId: "dot-spoof", url: window.location.href
            });
            window.webkit.messageHandlers.orbeConsole.postMessage({
              kind: "console", token: "\(token)", docId: "dot-spoof", level: "error", message: "trailing-dot-spoof"
            });
          } catch (_) {}
        });
        console.log("from-dotted-host");
      </script></body></html>
      """
    let server = try LocalLoopbackHTTPServer(responses: [
      "/evil": .html(evilHTML),
      "/plain.txt": .response(
        status: "200 OK", contentType: "text/plain; charset=utf-8", body: Data("victim".utf8)),
    ])
    defer { server.stop() }

    let dottedURL = URL(string: "http://localhost.:\(server.port)/evil")!
    let plainURL = URL(string: "http://localhost:\(server.port)/plain.txt")!
    loadAndWait(runtime, url: dottedURL)
    pumpMain(
      until: { runtime.consoleLog.entries.contains { $0.message == "from-dotted-host" } },
      timeout: 5, "末尾ドット付きホストの初期ログ収集")
    XCTAssertTrue(
      evalBool(runtime.webView, "window.origin === 'http://localhost.:\(server.port)'"),
      "前提: WKWebView のオリジンに末尾ドットが保持されている")

    loadAndWait(runtime, url: plainURL)
    XCTAssertTrue(
      holds(for: 0.15) {
        runtime.consoleLog.entries.isEmpty && runtime.consoleLog.errorCount == 0
      }, "末尾ドット付き FQDN の pagehide 偽送信が末尾ドット無しホストへ越境汚染しない")
  }
}
