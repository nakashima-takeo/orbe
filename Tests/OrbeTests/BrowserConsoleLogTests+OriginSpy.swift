import Foundation
import OrbeTestSupport
import WebKit
import XCTest

@testable import Orbe

/// 実 `WKScriptMessage` の捕捉・保留（再投入用）・実 `WKSecurityOrigin` 記録を行うテスト専用プロキシ。
@MainActor
final class ConsoleMessageSpy: NSObject, WKScriptMessageHandler {
  private weak var consoleLog: BrowserConsoleLog?
  private let withholdDocIdPrefix: String
  private(set) var withheldMessages: [WKScriptMessage] = []
  private(set) var allOrigins: [WKSecurityOrigin] = []

  init(consoleLog: BrowserConsoleLog, withholdDocIdPrefix: String) {
    self.consoleLog = consoleLog
    self.withholdDocIdPrefix = withholdDocIdPrefix
  }

  func userContentController(
    _ userContentController: WKUserContentController, didReceive message: WKScriptMessage
  ) {
    allOrigins.append(message.frameInfo.securityOrigin)
    if let dict = message.body as? [String: Any],
      let docId = dict["docId"] as? String,
      docId.hasPrefix(withholdDocIdPrefix)
    {
      withheldMessages.append(message)
      return
    }
    consoleLog?.handleScriptMessage(message)
  }
}

/// 実 `WKWebView` の `pagehide` 到達確認・実 `WKSecurityOrigin` 直接比較・捕捉メッセージ再投入補助。
extension BrowserConsoleLogTests {
  func installConsoleMessageSpy(
    on runtime: BrowserTabRuntime, withholdDocIdPrefix: String
  ) -> ConsoleMessageSpy {
    let ucc = runtime.webView.configuration.userContentController
    ucc.removeScriptMessageHandler(forName: BrowserConsoleLog.messageHandlerName)
    let spy = ConsoleMessageSpy(
      consoleLog: runtime.consoleLog, withholdDocIdPrefix: withholdDocIdPrefix)
    ucc.add(spy, name: BrowserConsoleLog.messageHandlerName)
    addTeardownBlock {
      MainActor.assumeIsolated {
        ucc.removeScriptMessageHandler(forName: BrowserConsoleLog.messageHandlerName)
      }
    }
    return spy
  }

  func assertRealCrossOriginPageHideAndReplayBlocked(
    targetURL: URL, expectedLegitMessage: String?, docIdPrefix: String,
    pageHideHitServer: LocalLoopbackHTTPServer
  ) throws {
    let runtime = makeRuntime()
    defer { runtime.invalidate() }
    let replayPrefix = "\(docIdPrefix)-replay-"
    let spy = installConsoleMessageSpy(on: runtime, withholdDocIdPrefix: replayPrefix)
    let evilHTML = makePageHideSpoofHTML(
      token: runtime.consoleLog.bridgeToken, targetURL: targetURL,
      replayDocId: "\(replayPrefix)doc", pageHideDocId: "\(docIdPrefix)-ph",
      beaconURL: "http://127.0.0.1:\(pageHideHitServer.port)/pagehide-hit")
    let evilServer = try LocalLoopbackHTTPServer(responses: ["/evil": .html(evilHTML)])
    defer { evilServer.stop() }

    let hitsBefore = pageHideHitServer.requestCount(for: "/pagehide-hit")
    loadAndWait(runtime, url: evilServer.url(for: "/evil"))
    pumpMain(
      until: {
        runtime.consoleLog.entries.contains { $0.message == "evil-ready" }
          && spy.withheldMessages.count >= 3
      }, timeout: 5, "遷移元のログと再投入用実 WKScriptMessage を捕捉する")

    loadAndWait(runtime, url: targetURL)
    pumpMain(
      until: { pageHideHitServer.requestCount(for: "/pagehide-hit") > hitsBefore }, timeout: 5,
      "前提: 遷移時に旧文書の pagehide が実発火している")
    if let expectedLegitMessage {
      pumpMain(
        until: { runtime.consoleLog.entries.contains { $0.message == expectedLegitMessage } },
        timeout: 5, "遷移先 HTML の正規ログ確認")
    }
    for message in spy.withheldMessages {
      runtime.consoleLog.handleScriptMessage(message)
    }
    if let expectedLegitMessage {
      XCTAssertEqual(runtime.consoleLog.entries.map(\.message), [expectedLegitMessage])
    } else {
      XCTAssertTrue(runtime.consoleLog.entries.isEmpty)
    }
    XCTAssertTrue(runtime.consoleLog.networkEntries.isEmpty)
    XCTAssertEqual(runtime.consoleLog.errorCount, 0)
  }

  func assertRealTrailingDotFQDNOriginAndReplayIsolation() throws {
    let runtime = makeRuntime()
    defer { runtime.invalidate() }
    let spy = installConsoleMessageSpy(on: runtime, withholdDocIdPrefix: "replay-dot-")
    let beaconServer = try LocalLoopbackHTTPServer(responses: [
      "/dot-hit": .response(status: "200 OK", contentType: "text/plain", body: Data("hit".utf8)),
      "/plain-html": .html("<!doctype html><body><script>console.log('plain-ok');</script></body>"),
    ])
    defer { beaconServer.stop() }

    // 1. 同一ポート上の実 WKSecurityOrigin（localhost. vs localhost）を直接比較する。
    let samePortDotted = URL(string: "http://localhost.:\(beaconServer.port)/plain-html")!
    let samePortPlain = URL(string: "http://localhost:\(beaconServer.port)/plain-html")!
    try assertRealSecurityOriginDistinguishesTrailingDot(
      dottedURL: samePortDotted, plainURL: samePortPlain, port: Int(beaconServer.port))

    // 2. 同一ポートの localhost. 実 WKScriptMessage（url も同一ポート localhost/plain.txt）を捕捉し、
    //    localhost 遷移完了後へ直接再投入して、URL 不一致に頼らず実 WKSecurityOrigin だけで遮断されることを検証。
    let exactHTML = makeSamePortTrailingDotSpoofHTML(
      token: runtime.consoleLog.bridgeToken,
      beaconURL: "http://127.0.0.1:\(beaconServer.port)/dot-hit")
    let exactServer = try LocalLoopbackHTTPServer(responses: [
      "/evil": .html(exactHTML),
      "/plain.txt": .response(
        status: "200 OK", contentType: "text/plain; charset=utf-8", body: Data("victim".utf8)),
    ])
    defer { exactServer.stop() }

    let exactDottedURL = URL(string: "http://localhost.:\(exactServer.port)/evil")!
    let samePortTargetPlainURL = URL(string: "http://localhost:\(exactServer.port)/plain.txt")!
    loadAndWait(runtime, url: exactDottedURL)
    pumpMain(
      until: {
        runtime.consoleLog.entries.contains { $0.message == "evil-ready" }
          && spy.withheldMessages.count >= 3
      }, timeout: 5, "末尾ドット付きホストの初期ログと再投入用実 WKScriptMessage を捕捉する")
    XCTAssertTrue(
      evalBool(runtime.webView, "window.origin === 'http://localhost.:\(exactServer.port)'"),
      "前提: WKWebView のオリジンに末尾ドットが保持されている")

    loadAndWait(runtime, url: samePortTargetPlainURL)
    pumpMain(
      until: { beaconServer.requestCount(for: "/dot-hit") >= 1 }, timeout: 5,
      "前提: 遷移時に旧文書の pagehide が実発火している")
    for message in spy.withheldMessages {
      runtime.consoleLog.handleScriptMessage(message)
    }
    XCTAssertTrue(
      runtime.consoleLog.entries.isEmpty && runtime.consoleLog.errorCount == 0,
      "同一ポートの localhost. 実 WKScriptMessage 再投入が localhost 遷移先を汚染しない")
  }

  private func assertRealSecurityOriginDistinguishesTrailingDot(
    dottedURL: URL, plainURL: URL, port: Int
  ) throws {
    let probe = makeRuntime()
    defer { probe.invalidate() }
    let spy = installConsoleMessageSpy(on: probe, withholdDocIdPrefix: "unused-")
    loadAndWait(probe, url: plainURL)
    pumpMain(
      until: { spy.allOrigins.contains { $0.host == "localhost" } }, timeout: 5, "localhost 捕捉")
    let plainOrigin = try XCTUnwrap(spy.allOrigins.first { $0.host == "localhost" })

    loadAndWait(probe, url: dottedURL)
    pumpMain(
      until: { spy.allOrigins.contains { $0.host == "localhost." } }, timeout: 5, "localhost. 捕捉")
    let dottedOrigin = try XCTUnwrap(spy.allOrigins.first { $0.host == "localhost." })

    let plainKey = BrowserConsoleLog.normalizedOrigin(from: plainOrigin)
    let dottedKey = BrowserConsoleLog.normalizedOrigin(from: dottedOrigin)
    XCTAssertEqual(
      plainKey, BrowserConsoleLog.OriginKey(scheme: "http", host: "localhost", port: port))
    XCTAssertEqual(
      dottedKey, BrowserConsoleLog.OriginKey(scheme: "http", host: "localhost.", port: port))
    XCTAssertNotEqual(plainKey, dottedKey, "実 WKSecurityOrigin オーバーロードが末尾ドット有無を区別する")
  }

  private func makeSamePortTrailingDotSpoofHTML(token: String, beaconURL: String) -> String {
    """
    <!doctype html><html><body><script>
      const targetURL = location.origin.replace("localhost.", "localhost") + "/plain.txt";
      const h = window.webkit && window.webkit.messageHandlers
        && window.webkit.messageHandlers["\(BrowserConsoleLog.messageHandlerName)"];
      if (h) {
        h.postMessage({
          kind: "documentStart", token: "\(token)", docId: "replay-dot-exact", url: targetURL
        });
        h.postMessage({
          kind: "console", token: "\(token)", docId: "replay-dot-exact",
          level: "error", message: "replay-spoof-err"
        });
        h.postMessage({
          kind: "network", token: "\(token)", docId: "replay-dot-exact",
          transport: "fetch", method: "GET", url: "/replay-spoof",
          status: 500, statusText: "Err", durationMs: 1
        });
      }
      window.addEventListener("pagehide", () => {
        navigator.sendBeacon("\(beaconURL)");
        if (!h) return;
        h.postMessage({
          kind: "documentStart", token: "\(token)", docId: "dot-ph-exact", url: targetURL
        });
        h.postMessage({
          kind: "console", token: "\(token)", docId: "dot-ph-exact",
          level: "error", message: "trailing-dot-spoof"
        });
      });
      console.log("evil-ready");
    </script></body></html>
    """
  }

  private func makePageHideSpoofHTML(
    token: String, targetURL: URL, replayDocId: String, pageHideDocId: String, beaconURL: String
  ) -> String {
    """
    <!doctype html><html><body><script>
      const h = window.webkit && window.webkit.messageHandlers
        && window.webkit.messageHandlers["\(BrowserConsoleLog.messageHandlerName)"];
      if (h) {
        h.postMessage({
          kind: "documentStart", token: "\(token)", docId: "\(replayDocId)",
          url: "\(targetURL.absoluteString)"
        });
        h.postMessage({
          kind: "console", token: "\(token)", docId: "\(replayDocId)",
          level: "error", message: "replay-spoof-err"
        });
        h.postMessage({
          kind: "network", token: "\(token)", docId: "\(replayDocId)",
          transport: "fetch", method: "GET", url: "/replay-spoof",
          status: 500, statusText: "Err", durationMs: 1
        });
      }
      window.addEventListener("pagehide", () => {
        navigator.sendBeacon("\(beaconURL)");
        if (!h) return;
        h.postMessage({
          kind: "documentStart", token: "\(token)", docId: "\(pageHideDocId)",
          url: "\(targetURL.absoluteString)"
        });
        h.postMessage({
          kind: "console", token: "\(token)", docId: "\(pageHideDocId)",
          level: "error", message: "pson-spoof-err"
        });
      });
      console.log("evil-ready");
    </script></body></html>
    """
  }
}
