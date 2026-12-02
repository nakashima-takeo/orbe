import Foundation
import OrbeTestSupport
import WebKit
import XCTest

@testable import Orbe

/// `BrowserConsoleLog` の注入スクリプト耐改ざん性・DoS 境界・`WeakScriptMessageHandler` 弱参照プロキシ検証。
extension BrowserConsoleLogTests {
  /// ページ側がネイティブ関数・prototype・`window.webkit.messageHandlers` を改ざんしても
  /// ページ動作と収集が壊れないこと、`fetch` の Promise 透過返却、巨大コレクション／IPC 境界防御、
  /// および `WeakScriptMessageHandler` の真の弱参照プロキシ性を守る。
  func testBootstrapTamperResilienceDoSBoundsAndWeakScriptMessageHandlerProxy() throws {
    assertWeakScriptMessageHandlerAndSwiftLengthBounds()
    try assertRealWebViewTamperAndDoSBounds()
  }

  private func assertWeakScriptMessageHandlerAndSwiftLengthBounds() {
    final class DummyTarget {}
    weak var weakTarget: DummyTarget?
    var handler: WeakScriptMessageHandler?
    do {
      let target = DummyTarget()
      weakTarget = target
      handler = WeakScriptMessageHandler(target: target) { _, _ in }
      XCTAssertNotNil(weakTarget)
    }
    withExtendedLifetime(handler) {
      XCTAssertNil(weakTarget, "WeakScriptMessageHandler は target を弱参照のみで保持する")
    }

    let huge = String(repeating: "a", count: 100_000)
    XCTAssertFalse(BrowserConsoleLog.fitsWithinUTF8Bytes(huge, limit: 128))
    XCTAssertTrue(BrowserConsoleLog.fitsWithinUTF8Bytes("error", limit: 16))
    XCTAssertFalse(
      BrowserConsoleLog.fitsWithinUTF8Bytes("ああああああ", limit: 16),
      "マルチバイト文字列は文字数ではなく UTF-8 バイト数で判定する（6 文字 = 18 バイト > 16）")
    XCTAssertTrue(
      BrowserConsoleLog.fitsWithinUTF8Bytes("あああああ", limit: 16),
      "5 文字 = 15 バイト <= 16 は受理される")
    let guardLog = BrowserConsoleLog(now: { Date(timeIntervalSince1970: 1_800_000_000) })
    let tok = guardLog.bridgeToken
    guardLog.handleScriptPayload(["kind": "documentStart", "token": tok, "docId": "ok-doc"])
    guardLog.handleScriptPayload([
      "kind": huge, "token": tok, "docId": "ok-doc", "level": "error", "message": "bad-kind",
    ])
    XCTAssertTrue(guardLog.entries.isEmpty, "上限超え kind は即拒否する")
    guardLog.handleScriptPayload([
      "kind": "console", "token": tok, "docId": "ok-doc", "level": huge, "message": "fallback-log",
    ])
    guardLog.handleScriptPayload([
      "kind": "network", "token": tok, "docId": "ok-doc", "transport": huge, "method": "GET",
      "url": "/x", "status": 500,
    ])
    XCTAssertEqual(guardLog.entries.last?.level, .log, "上限超え level は lowercased せず .log へフォールバック")
    XCTAssertTrue(guardLog.networkEntries.isEmpty, "上限超え transport は即拒否する")
  }

  private func assertRealWebViewTamperAndDoSBounds() throws {
    let runtime = makeRuntime()
    defer { runtime.invalidate() }
    try assertRealWebViewTamperResilience(runtime: runtime)
    try assertRealWebViewDoSBounds(runtime: runtime)
  }

  private func assertRealWebViewTamperResilience(runtime: BrowserTabRuntime) throws {
    let closedPort = try LocalLoopbackHTTPServer.reserveClosedPort()
    let tamperHTML = """
      <!doctype html><html><body><script>
        window.__tamperOk = false;
        window.__postTamperFetch = false;
        window.__caughtReject = false;
        const savedThen = Promise.prototype.then;
        Object.defineProperty(window, "performance", { value: undefined, configurable: true });
        Promise.prototype.then = () => { throw new Error("tampered-then"); };
        WeakMap.prototype.get = () => { throw new Error("tampered-wm"); };
        EventTarget.prototype.addEventListener = () => { throw new Error("tampered-ael"); };
        delete window.webkit.messageHandlers;
        const pOk = window.fetch("/ok");
        savedThen.call(pOk, () => { window.__postTamperFetch = true; });
        const pFail = window.fetch("http://127.0.0.1:\(closedPort)/fail");
        savedThen.call(pFail, undefined, () => { window.__caughtReject = true; });
        console.log("after-tamper");
        const xhr = new XMLHttpRequest();
        xhr.open("GET", "/ok");
        xhr.onload = () => { window.__tamperOk = true; };
        xhr.send();
      </script></body></html>
      """
    let server = try LocalLoopbackHTTPServer(responses: [
      "/tamper": .html(tamperHTML),
      "/ok": .response(status: "200 OK", contentType: "text/plain", body: Data("ok".utf8)),
    ])
    defer { server.stop() }

    loadAndWait(runtime, url: server.url(for: "/tamper"))
    pumpMain(
      until: {
        self.evalBool(
          runtime.webView,
          "window.__tamperOk && window.__postTamperFetch && window.__caughtReject")
          && runtime.consoleLog.entries.contains { $0.message == "after-tamper" }
          && runtime.consoleLog.networkEntries.contains {
            $0.transport == "xhr" && $0.status == 200
          }
          && runtime.consoleLog.networkEntries.contains {
            $0.transport == "fetch" && $0.status == 200
          }
          && runtime.consoleLog.networkEntries.contains {
            $0.transport == "fetch" && $0.status == 0
          }
      }, timeout: 6, "performance 削除・Promise.prototype.then 改ざん後も fetch Promise 透過と収集が壊れない")
    XCTAssertFalse(
      runtime.consoleLog.entries.contains { $0.message.contains("Unhandled Promise Rejection") },
      "捕捉済み fetch 失敗が fetch フックの派生 Promise で未処理拒否へ化けない")
  }

  private func assertRealWebViewDoSBounds(runtime: BrowserTabRuntime) throws {
    let dosHTML = """
      <!doctype html><html><body><script>
        const bigTyped = new Uint8Array(2000000);
        bigTyped[0] = 7; bigTyped[1] = 9;
        const bigMap = new Map();
        const bigSet = new Set();
        const bigObj = {};
        for (let i = 0; i < 5000; i++) {
          bigMap.set(i, i);
          bigSet.add(i);
          bigObj["k" + i] = i;
        }
        console.log(bigTyped);
        console.log(bigMap);
        console.log(bigSet);
        console.log(bigObj);
        console.log(new DataView(new ArrayBuffer(1024)));
        console.log("x".repeat(50000));
        console.log(...Array.from({ length: 120 }, (_, i) => "arg" + i));
        window.__dosDone = true;
      </script></body></html>
      """
    let server = try LocalLoopbackHTTPServer(responses: ["/dos": .html(dosHTML)])
    defer { server.stop() }

    loadAndWait(runtime, url: server.url(for: "/dos"))
    pumpMain(
      until: {
        self.evalBool(runtime.webView, "window.__dosDone")
          && runtime.consoleLog.entries.count >= 7
      }, timeout: 6, "巨大 TypedArray / Map / Set / plain object / DataView / 長大文字列が高速に打ち切り記録される")
    let messages = runtime.consoleLog.entries.map(\.message)
    XCTAssertTrue(messages.contains { $0.hasPrefix("Uint8Array(2000000) [7, 9,") })
    XCTAssertTrue(messages.contains { $0.hasPrefix("Map(5000) {") && $0.contains("… +4980") })
    XCTAssertTrue(messages.contains { $0.hasPrefix("Set(5000) {") && $0.contains("… +4980") })
    XCTAssertTrue(messages.contains { $0.contains("k0: 0") && $0.contains("…") })
    XCTAssertTrue(messages.contains { $0.contains("DataView(1024)") })
    XCTAssertTrue(
      messages.contains {
        $0.hasPrefix("xxxx") && $0.count <= BrowserConsoleLog.maxMessageLength
      }, "50,000 文字の console.log は maxMessageLength 以内へ切り詰められる")
    XCTAssertTrue(messages.contains { $0.contains("arg63") && !$0.contains("arg100") })

    let evalEntry = evalAndLast(runtime, "'x'.repeat(50000)")
    XCTAssertLessThanOrEqual(
      evalEntry.message.count, BrowserConsoleLog.maxMessageLength,
      "Console 評価の長大文字列も maxMessageLength 以内へ切り詰められる")
  }
}
