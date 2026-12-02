import AppKit
import OrbeTestSupport
import WebKit
import XCTest

@testable import Orbe

/// タブ単位の Console / Network 自動収集・文書世代（`docId`）と非スクリプト遷移の境界クリア・
/// 偽装 `documentStart` のオリジン照合・同一 URL 再遷移収束・ペイロード上限/ホワイトリスト・
/// 赤エラーバッジ集計規則・500 件上限・Bidi 無害化・CSP 非依存 JS 評価・BFCache 継続収集を守る。
///
/// 壊れると何が起きるか。別ページや非スクリプト文書へ遷移しても旧ページのエラーや赤バッジが消えない、
/// クロスオリジン iframe や偽装 `documentStart` でログ改ざん・消去ができる、BFCache 戻りで収集が止まる、
/// `opaque` / `Request.signal` 中断で赤バッジが誤点灯する、あるいは `WKUserContentController` がリークする。
@MainActor
final class BrowserConsoleLogTests: OrbeTestCase {
  /// 文書境界状態機械: 通常遷移後に非スクリプト文書へ移るとクリアされ、引退済み `docId` の遅延通知と
  /// 再送 `documentStart`（復活・現文書消去の両面）を拒否する。`documentStart` 先着→`didCommit` 後着は初期エラーを保持。
  func testDocumentCommitPhaseClearsNonScriptNavigationAndBlocksRetiredDocId() {
    let log = BrowserConsoleLog(now: { Date(timeIntervalSince1970: 1_800_000_000) })
    let page1URL = URL(string: "http://127.0.0.1:8000/page1")!
    let plainURL = URL(string: "http://127.0.0.1:8000/plain.txt")!
    let page2URL = URL(string: "http://127.0.0.1:8000/page2")!
    let localOrigin = BrowserConsoleLog.OriginKey(scheme: "http", host: "127.0.0.1", port: 8000)

    // 1. 通常 HTML: didCommit 先着 → documentStart 後着 → エラー記録。
    let tok = log.bridgeToken
    log.handleDidCommit(url: page1URL)
    log.handleScriptPayload(
      ["kind": "documentStart", "token": tok, "docId": "doc-1", "url": page1URL.absoluteString],
      senderOrigin: localOrigin)
    log.handleScriptPayload(
      ["kind": "console", "token": tok, "docId": "doc-1", "level": "error", "message": "err-1"],
      senderOrigin: localOrigin)
    XCTAssertEqual(log.entries.count, 1)
    XCTAssertEqual(log.errorCount, 1)

    // 2. 非スクリプト文書へ遷移: 引退済み doc-1 の遅延通知・再送 documentStart による復活をどちらも拒否する。
    log.handleDidCommit(url: plainURL)
    XCTAssertTrue(log.entries.isEmpty)
    XCTAssertEqual(log.errorCount, 0)
    log.handleScriptPayload(
      ["kind": "console", "token": tok, "docId": "doc-1", "level": "error", "message": "late-err"],
      senderOrigin: localOrigin)
    XCTAssertTrue(log.entries.isEmpty, "引退済み docId の遅延メッセージは再採用しない")
    log.handleScriptPayload(
      ["kind": "documentStart", "token": tok, "docId": "doc-1", "url": page1URL.absoluteString],
      senderOrigin: localOrigin)
    log.handleScriptPayload(
      [
        "kind": "console", "token": tok, "docId": "doc-1", "level": "error",
        "message": "resurrected-err",
      ],
      senderOrigin: localOrigin)
    XCTAssertTrue(log.entries.isEmpty, "引退済み docId の documentStart で再採用・復活しない")
    XCTAssertEqual(log.errorCount, 0)

    // 3. documentStart 先着→初期エラー→didCommit 後着で保持され、その後の引退済み doc-1 再送でも消されない。
    log.handleScriptPayload(
      ["kind": "documentStart", "token": tok, "docId": "doc-2", "url": page2URL.absoluteString],
      senderOrigin: localOrigin)
    log.handleScriptPayload(
      ["kind": "console", "token": tok, "docId": "doc-2", "level": "error", "message": "boot-err"],
      senderOrigin: localOrigin)
    log.handleDidCommit(url: page2URL)
    XCTAssertEqual(log.entries.map(\.message), ["boot-err"])
    XCTAssertEqual(log.errorCount, 1)

    log.handleScriptPayload(
      ["kind": "documentStart", "token": tok, "docId": "doc-1", "url": page1URL.absoluteString],
      senderOrigin: localOrigin)
    XCTAssertEqual(log.entries.map(\.message), ["boot-err"], "引退済み docId の再送で現文書ログを消さない")
    log.handleScriptPayload(
      [
        "kind": "console", "token": tok, "docId": "doc-2", "level": "log", "message": "after-spoof",
      ],
      senderOrigin: localOrigin)
    XCTAssertEqual(log.entries.map(\.message), ["boot-err", "after-spoof"])
  }

  /// 偽装 `documentStart` の別オリジン非スクリプト文書クリア保護（`senderOrigin` 照合）と、
  /// 非スクリプト文書完了（`handleNavigationSettled`）後の同一 URL 再遷移 `documentStart` 先着を守る。
  func testDocumentStartOriginGuardAndSettledSameURLReload() {
    let log = BrowserConsoleLog(now: { Date(timeIntervalSince1970: 1_800_000_000) })
    let evilOrigin = BrowserConsoleLog.OriginKey(scheme: "http", host: "evil.example", port: 8000)
    let victimOrigin = BrowserConsoleLog.OriginKey(
      scheme: "http", host: "victim.example", port: 8000)
    let victimURL = URL(string: "http://victim.example:8000/plain.txt")!

    // 1. 偽装 documentStart（ペイロード url 詐称）でも senderOrigin 不一致なら didCommit で必ずクリア・引退。
    post(
      log, ["kind": "documentStart", "docId": "spoof-1", "url": victimURL.absoluteString],
      sender: evilOrigin)
    post(
      log, ["kind": "console", "docId": "spoof-1", "level": "error", "message": "spoof-err"],
      sender: evilOrigin)
    XCTAssertEqual(log.errorCount, 1)
    log.handleDidCommit(url: victimURL)
    XCTAssertTrue(log.entries.isEmpty, "別オリジンの非スクリプト遷移で前ページ偽ログを持ち越さない")
    XCTAssertEqual(log.errorCount, 0)
    post(
      log, ["kind": "console", "docId": "spoof-1", "level": "error", "message": "spoof-late"],
      sender: victimOrigin)
    XCTAssertTrue(log.entries.isEmpty, "クリアされた偽装 docId は同一オリジン送信でも引退済みとして拒否される")

    assertNilOriginRejectedAfterCommitAndClearedPreCommit(log: log, victimURL: victimURL)

    // 2. 非スクリプト文書完了（handleNavigationSettled）後に同一 URL へ再遷移し documentStart が先着しても保持。
    let sameURL = URL(string: "http://127.0.0.1:8000/dynamic")!
    let localOrigin = BrowserConsoleLog.OriginKey(scheme: "http", host: "127.0.0.1", port: 8000)
    log.handleDidCommit(url: sameURL)
    log.handleNavigationSettled()
    post(
      log, ["kind": "documentStart", "docId": "doc-same-reload", "url": sameURL.absoluteString],
      sender: localOrigin)
    post(
      log,
      ["kind": "console", "docId": "doc-same-reload", "level": "error", "message": "reload-boot"],
      sender: localOrigin)
    log.handleDidCommit(url: sameURL)
    XCTAssertEqual(log.entries.map(\.message), ["reload-boot"], "同一 URL 再遷移の先着エラーを消さない")
    XCTAssertEqual(log.errorCount, 1)

    // 対照: 通常順（didCommit → documentStart）で収束した後の次非スクリプト didCommit は正しくクリアする。
    log.handleDidCommit(url: sameURL)
    post(
      log, ["kind": "documentStart", "docId": "doc-normal", "url": sameURL.absoluteString],
      sender: localOrigin)
    post(
      log, ["kind": "console", "docId": "doc-normal", "level": "error", "message": "normal-err"],
      sender: localOrigin)
    log.handleDidCommit(url: sameURL)
    XCTAssertTrue(log.entries.isEmpty)
    XCTAssertEqual(log.errorCount, 0)
  }

  private func assertNilOriginRejectedAfterCommitAndClearedPreCommit(
    log: BrowserConsoleLog, victimURL: URL
  ) {
    // コミット済みオリジン確定後に届く senderOrigin 解決不能（nil）は入口で拒否する。
    let tok = log.bridgeToken
    log.handleScriptPayload(
      [
        "kind": "documentStart", "token": tok, "docId": "nil-after",
        "url": victimURL.absoluteString,
      ],
      senderOrigin: nil)
    log.handleScriptPayload(
      ["kind": "console", "token": tok, "docId": "nil-after", "level": "error", "message": "x"],
      senderOrigin: nil)
    XCTAssertTrue(log.entries.isEmpty)
    XCTAssertEqual(log.errorCount, 0)

    // 初回コミット前に先着した senderOrigin 解決不能（nil）も didCommit で安全側クリアする。
    let preCommitLog = BrowserConsoleLog(now: { Date(timeIntervalSince1970: 1_800_000_000) })
    let preTok = preCommitLog.bridgeToken
    preCommitLog.handleScriptPayload(
      [
        "kind": "documentStart", "token": preTok, "docId": "nil-origin",
        "url": victimURL.absoluteString,
      ],
      senderOrigin: nil)
    preCommitLog.handleScriptPayload(
      [
        "kind": "console", "token": preTok, "docId": "nil-origin", "level": "error",
        "message": "opaque-err",
      ],
      senderOrigin: nil)
    XCTAssertEqual(preCommitLog.errorCount, 1)
    preCommitLog.handleDidCommit(url: victimURL)
    XCTAssertTrue(preCommitLog.entries.isEmpty)
    XCTAssertEqual(preCommitLog.errorCount, 0)
  }

  /// Console/Network 各 500 件上限の古い順破棄、`errorCount > 0` 事前条件付きの `clear()`、
  /// フィルタ分類、および Bidi/制御文字サニタイズ（改行・タブ維持）を守る。
  func testBufferLimitsFilteringClearAndSanitization() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let log = BrowserConsoleLog(now: { now })
    for i in 0..<(BrowserConsoleLog.maxEntries + 4) {
      log.appendConsoleEntry(level: .log, message: "msg-\(i)")
    }
    log.appendConsoleEntry(level: .error, message: "msg-err")
    XCTAssertEqual(log.entries.count, BrowserConsoleLog.maxEntries)
    XCTAssertEqual(log.entries.first?.message, "msg-5", "Console 上限超過時は最古から破棄する")
    XCTAssertEqual(log.errorCount, 1, "事前条件: clear() 前に errorCount > 0")

    for i in 0..<(BrowserConsoleLog.maxEntries + 5) {
      log.appendNetworkEntry(
        BrowserNetworkEntry(
          id: UUID(), transport: "fetch", method: "GET", url: "/req-\(i)",
          status: 200, statusText: "OK", durationMs: 1, aborted: false, timestamp: now))
    }
    XCTAssertEqual(log.networkEntries.count, BrowserConsoleLog.maxEntries)
    XCTAssertEqual(log.networkEntries.first?.url, "/req-5", "Network 上限超過時は最古から破棄する")

    log.clear()
    XCTAssertTrue(log.entries.isEmpty)
    XCTAssertTrue(log.networkEntries.isEmpty)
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

  /// 不信ペイロードに対する `docId` 128B 上限、`transport` 許可リスト（`fetch`/`xhr` のみ）、
  /// および `method` の Bidi・制御文字除去・32 文字上限・空時 `"GET"` フォールバックを守る。
  func testPayloadGuardsDocIdByteLimitTransportAllowlistAndMethodSanitization() {
    let log = BrowserConsoleLog(now: { Date(timeIntervalSince1970: 1_800_000_000) })
    let origin = BrowserConsoleLog.OriginKey(scheme: "http", host: "127.0.0.1", port: 8000)

    // 1. docId は UTF-8 128B まで受理し、空・129B ASCII・129B マルチバイトは破棄して既存ログを保護。
    let tok = log.bridgeToken
    let validDocId = String(repeating: "a", count: BrowserConsoleLog.maxDocIdUTF8Bytes)
    log.handleScriptPayload(
      ["kind": "documentStart", "token": tok, "docId": validDocId], senderOrigin: origin)
    log.handleScriptPayload(
      ["kind": "console", "token": tok, "docId": validDocId, "level": "log", "message": "ok-128"],
      senderOrigin: origin)
    XCTAssertEqual(log.entries.map(\.message), ["ok-128"])

    let tooLongASCII = String(repeating: "b", count: BrowserConsoleLog.maxDocIdUTF8Bytes + 1)
    let tooLongUTF8 = String(repeating: "あ", count: 43)  // 43 * 3 = 129 bytes
    for badDocId in ["", tooLongASCII, tooLongUTF8] {
      log.handleScriptPayload(
        ["kind": "documentStart", "token": tok, "docId": badDocId], senderOrigin: origin)
      log.handleScriptPayload(
        ["kind": "console", "token": tok, "docId": badDocId, "level": "error", "message": "bad"],
        senderOrigin: origin)
    }
    XCTAssertEqual(log.entries.map(\.message), ["ok-128"], "上限超過・空 docId は無視し既存ログを消さない")
    XCTAssertEqual(log.errorCount, 0)

    // 2. transport 許可リスト: fetch / xhr のみ受理し、未知 transport は 500 でも破棄する。
    for badTransport in ["beacon", "websocket", ""] {
      log.handleScriptPayload(
        [
          "kind": "network", "token": tok, "docId": validDocId, "transport": badTransport,
          "method": "POST", "url": "/bad", "status": 500, "statusText": "Err", "durationMs": 1,
        ], senderOrigin: origin)
    }
    XCTAssertTrue(log.networkEntries.isEmpty, "許可リスト外の transport は破棄する")
    XCTAssertEqual(log.errorCount, 0)

    // 3. method サニタイズ（大文字化・Bidi/制御/改行/タブ除去・32 文字上限・空時 GET）。
    struct MethodCase {
      let transport, method, expectedTransport, expectedMethod: String
    }
    let cases: [MethodCase] = [
      .init(
        transport: "FETCH", method: " \tpo\u{202E}st\n\u{0000} ",
        expectedTransport: "fetch", expectedMethod: "POST"),
      .init(
        transport: "XHR", method: String(repeating: "x", count: 40),
        expectedTransport: "xhr", expectedMethod: String(repeating: "X", count: 32)),
      .init(
        transport: "fetch", method: "\n\t\u{202E}  ",
        expectedTransport: "fetch", expectedMethod: "GET"),
    ]
    for item in cases {
      log.handleScriptPayload(
        [
          "kind": "network", "token": tok, "docId": validDocId, "transport": item.transport,
          "method": item.method, "url": "/ok", "status": 200, "statusText": "OK", "durationMs": 2,
        ], senderOrigin: origin)
    }
    XCTAssertEqual(log.networkEntries.map(\.transport), cases.map(\.expectedTransport))
    XCTAssertEqual(log.networkEntries.map(\.method), cases.map(\.expectedMethod))
  }

  // MARK: - 共有補助

  func makeRuntime() -> BrowserTabRuntime {
    let store = BrowserDataStoreRegistry().store(for: UUID())
    return BrowserTabRuntime(tabId: UUID(), profileId: UUID(), dataStore: store)
  }

  @discardableResult
  func hostWebView(_ webView: WKWebView) -> OrbeWindowFake {
    let size = NSSize(width: 480, height: 320)
    let window = holdUntilTestEnds(
      OrbeWindowFake(
        contentRect: NSRect(origin: .zero, size: size),
        styleMask: [.titled], backing: .buffered, defer: false))
    let container = NSView(frame: NSRect(origin: .zero, size: size))
    webView.frame = container.bounds
    container.addSubview(webView)
    window.contentView = container
    container.layoutSubtreeIfNeeded()
    addTeardownBlock { MainActor.assumeIsolated { window.contentView = nil } }
    return window
  }

  func loadAndWait(_ runtime: BrowserTabRuntime, url: URL) {
    var finished = false
    runtime.onNavigationFinish = { finished = true }
    runtime.load(url)
    pumpMain(until: { finished }, timeout: 5, "\(url.path) の読込完了")
  }

  func evalAndLast(_ runtime: BrowserTabRuntime, _ code: String) -> BrowserConsoleEntry {
    var done = false
    runtime.consoleLog.evaluateJavaScript(code, in: runtime.webView) { done = true }
    pumpMain(until: { done }, timeout: 5, "評価完了: \(code)")
    return runtime.consoleLog.entries.last!
  }

  func evalBool(_ webView: WKWebView, _ expr: String) -> Bool {
    var value: Bool?
    webView.evaluateJavaScript(expr, in: nil, in: .page) { res in
      DispatchQueue.main.async {
        if case .success(let b) = res { value = b as? Bool ?? false } else { value = false }
      }
    }
    pumpMain(until: { value != nil }, timeout: 5, "JS 真偽評価")
    return value ?? false
  }

  func evalInt(_ webView: WKWebView, _ expr: String) -> Int {
    var value: Int?
    webView.evaluateJavaScript(expr, in: nil, in: .page) { res in
      DispatchQueue.main.async {
        if case .success(let n) = res {
          value = (n as? NSNumber)?.intValue ?? -1
        } else {
          value = -1
        }
      }
    }
    pumpMain(until: { value != nil }, timeout: 5, "JS 整数評価")
    return value ?? -1
  }
}
