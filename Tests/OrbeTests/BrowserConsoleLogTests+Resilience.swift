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
    XCTAssertNil(weakTarget, "WeakScriptMessageHandler は target を弱参照のみで保持する")
    _ = handler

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
  }

  private func assertRealWebViewTamperAndDoSBounds() throws {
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
          && runtime.consoleLog.networkEntries.contains {
            $0.transport == "xhr" && $0.status == 200
          }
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
