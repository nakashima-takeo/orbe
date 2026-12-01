import Foundation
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

  private func assertWebViewOriginIndependentAcceptanceAndPreCommitRejection() {
    let evilURL = URL(string: "http://evil.example:8000/old")!
    let victimURL = URL(string: "http://victim.example:8000/new")!
    let evilOrigin = BrowserConsoleLog.OriginKey(scheme: "http", host: "evil.example", port: 8000)
    let victimOrigin = BrowserConsoleLog.OriginKey(
      scheme: "http", host: "victim.example", port: 8000)

    // 1. committedOrigin != webViewOrigin: webViewOrigin に一致する新文書 documentStart のみ先着許容。
    let transitionLog = BrowserConsoleLog(now: { Date(timeIntervalSince1970: 1_800_000_000) })
    transitionLog.handleDidCommit(url: evilURL)
    transitionLog.handleScriptPayload(
      [
        "kind": "documentStart", "docId": "blocked-before-url-switch",
        "url": victimURL.absoluteString,
      ],
      senderOrigin: victimOrigin, webViewOrigin: evilOrigin, frameURL: victimURL)
    transitionLog.handleScriptPayload(
      ["kind": "console", "docId": "blocked-before-url-switch", "level": "error", "message": "no"],
      senderOrigin: victimOrigin, webViewOrigin: evilOrigin, frameURL: victimURL)
    XCTAssertTrue(transitionLog.entries.isEmpty, "webViewOrigin 未切替の異オリジンは拒否する")

    transitionLog.handleScriptPayload(
      ["kind": "documentStart", "docId": "early-victim", "url": victimURL.absoluteString],
      senderOrigin: victimOrigin, webViewOrigin: victimOrigin, frameURL: victimURL)
    transitionLog.handleScriptPayload(
      ["kind": "console", "docId": "early-victim", "level": "error", "message": "boot-victim"],
      senderOrigin: victimOrigin, webViewOrigin: victimOrigin, frameURL: victimURL)
    transitionLog.handleDidCommit(url: victimURL)
    XCTAssertEqual(
      transitionLog.entries.map(\.message), ["boot-victim"],
      "committedOrigin != webViewOrigin で先着した新文書ログを didCommit 後も保持する")
    XCTAssertEqual(transitionLog.errorCount, 1)

    // 2. committedOrigin == nil && webViewOrigin != nil: 初回コミット前でも異オリジン全 kind を拒否。
    let preCommitLog = BrowserConsoleLog(now: { Date(timeIntervalSince1970: 1_800_000_000) })
    preCommitLog.handleScriptPayload(
      ["kind": "documentStart", "docId": "pre-spoof", "url": victimURL.absoluteString],
      senderOrigin: evilOrigin, webViewOrigin: victimOrigin, frameURL: evilURL)
    preCommitLog.handleScriptPayload(
      ["kind": "console", "docId": "pre-spoof", "level": "error", "message": "pre-err"],
      senderOrigin: evilOrigin, webViewOrigin: victimOrigin, frameURL: evilURL)
    preCommitLog.handleScriptPayload(
      [
        "kind": "network", "docId": "pre-spoof", "transport": "fetch",
        "method": "GET", "url": "/pre", "status": 500, "statusText": "Err", "durationMs": 1,
      ], senderOrigin: evilOrigin, webViewOrigin: victimOrigin, frameURL: evilURL)
    XCTAssertTrue(preCommitLog.entries.isEmpty, "初回コミット前でも webViewOrigin 不一致は拒否する")
    XCTAssertTrue(preCommitLog.networkEntries.isEmpty)
    XCTAssertEqual(preCommitLog.errorCount, 0)

    // 対照: 同一状態で webViewOrigin 一致の senderOrigin は受理される。
    preCommitLog.handleScriptPayload(
      ["kind": "documentStart", "docId": "pre-ok", "url": victimURL.absoluteString],
      senderOrigin: victimOrigin, webViewOrigin: victimOrigin, frameURL: victimURL)
    preCommitLog.handleScriptPayload(
      ["kind": "console", "docId": "pre-ok", "level": "log", "message": "pre-legit"],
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
    keepLog.handleScriptPayload(
      ["kind": "documentStart", "docId": "doc-next", "url": page1URL.absoluteString],
      senderOrigin: origin, webViewOrigin: origin, frameURL: page2URL)
    keepLog.handleScriptPayload(
      ["kind": "console", "docId": "doc-next", "level": "error", "message": "next-boot"],
      senderOrigin: origin, webViewOrigin: origin, frameURL: page2URL)
    keepLog.handleDidCommit(url: page2URL)
    XCTAssertEqual(
      keepLog.entries.map(\.message), ["next-boot"],
      "dict[\"url\"] 詐称より frameURL を優先し、先着した次文書初期エラーを didCommit 後も保持する")
    XCTAssertEqual(keepLog.errorCount, 1)

    // 2. 対照: dict["url"] が別 page2 を詐称していても frameURL(page1) 一致を優先して .idle へ収束し、
    //    続く page2 への非スクリプト遷移では旧ログをクリアする。
    let clearLog = BrowserConsoleLog(now: { Date(timeIntervalSince1970: 1_800_000_000) })
    clearLog.handleDidCommit(url: page1URL)
    clearLog.handleScriptPayload(
      ["kind": "documentStart", "docId": "doc-cur", "url": page2URL.absoluteString],
      senderOrigin: origin, webViewOrigin: origin, frameURL: page1URL)
    clearLog.handleScriptPayload(
      ["kind": "console", "docId": "doc-cur", "level": "error", "message": "cur-err"],
      senderOrigin: origin, webViewOrigin: origin, frameURL: page1URL)
    clearLog.handleDidCommit(url: page2URL)
    XCTAssertTrue(
      clearLog.entries.isEmpty,
      "frameURL が現文書と一致していれば dict[\"url\"] 詐称で次文書先着へ化けず、次 didCommit でクリアされる")
    XCTAssertEqual(clearLog.errorCount, 0)
  }
}
