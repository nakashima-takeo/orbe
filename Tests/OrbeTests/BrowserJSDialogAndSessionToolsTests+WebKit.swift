import Foundation
import OrbeTestSupport
import WebKit
import XCTest

@testable import Orbe

/// 実 `WKWebView` + `BrowserSession` 結線による JS ダイアログのオリジン境界・提示可否即応答・
/// `confirm`/`prompt` OK 応答・ライフサイクル解放・未開始 `pendingNavigation` 正規化一致を守る。
extension BrowserJSDialogAndSessionToolsTests {
  func testWebKitJSDialogOriginBoundaryResponsesLifecycleAndNormalizedPendingClear() throws {
    let crossServer = try LocalLoopbackHTTPServer(routes: [
      "/cross": Self.crossIframeDialogHTML
    ])
    let mainServer = try LocalLoopbackHTTPServer(routes: [
      "/main": Self.mainIframeDialogHTML(crossURL: crossServer.url(for: "/cross").absoluteString),
      "/next": "<!doctype html><p>next</p>",
    ])
    defer { crossServer.stop(); mainServer.stop() }

    let session = BrowserSession(
      store: BrowserStore.inMemory(), services: BrowserToolsServicesFake())
    session.start(initialWorkspaceId: UUID())
    session.setBrowserOpen(true)
    var canPresent = false
    session.canPresentJSDialogForTab = { _ in canPresent }
    defer { session.stop(flushingActiveTab: false) }

    let runtime = try openAndLoad(session, url: mainServer.url(for: "/main"))

    // 1. 提示不可時は実 WKUIDelegate 経由で即キャンセル応答する。
    let deniedResult = evalString(
      runtime.webView,
      "JSON.stringify({ c: confirm('no'), p: prompt('no', 'd') })")
    XCTAssertEqual(deniedResult, #"{"c":false,"p":null}"#, "提示不可時は即キャンセル応答する")

    // 2. 提示許可中でもクロスオリジン・sandbox(opaque) iframe は即キャンセル応答する。
    canPresent = true
    assertCrossOriginAndSandboxIframesBlocked(in: runtime)

    // 3. メインフレームの confirm OK (true) と prompt OK (編集文字列) の実応答。
    assertMainFrameConfirmAndPromptOK(
      in: runtime, expectedOrigin: BrowserURLInput.siteHostKey(for: mainServer.url(for: "/main")))

    // 4. ライフサイクル境界（didCommit / stop）と未開始 pendingNavigation の正規化一致。
    assertLifecycleAndNormalizedPendingMatch(
      session: session, runtime: runtime, nextURL: mainServer.url(for: "/next"))
  }

  private func assertCrossOriginAndSandboxIframesBlocked(in runtime: BrowserTabRuntime) {
    evalJS(
      runtime.webView,
      """
      document.getElementById('cross').contentWindow.postMessage('go', '*');
      document.getElementById('sand').contentWindow.postMessage('go', '*');
      """)
    pumpMain(
      until: {
        self.evalString(runtime.webView, "Object.keys(window.__msgs).sort().join(',')")
          == "cross,sand"
      }, timeout: 5, "クロスオリジン・sandbox iframe の即時キャンセル応答")
    XCTAssertEqual(
      evalString(runtime.webView, "JSON.stringify(window.__msgs.cross)"),
      #"{"c":false,"p":null}"#, "クロスオリジン iframe のダイアログを遮断する")
    XCTAssertEqual(
      evalString(runtime.webView, "JSON.stringify(window.__msgs.sand)"),
      #"{"c":false,"p":null}"#, "sandbox opaque iframe のダイアログを遮断する")
    XCTAssertNil(runtime.dialogQueue.current)
  }

  private func assertMainFrameConfirmAndPromptOK(
    in runtime: BrowserTabRuntime, expectedOrigin: String?
  ) {
    var okResult: String?
    runtime.webView.evaluateJavaScript(
      "(() => JSON.stringify({ c: confirm('ok?'), p: prompt('who?', 'init') }))()"
    ) { val, _ in DispatchQueue.main.async { okResult = val as? String } }
    pumpMain(until: { runtime.dialogQueue.current != nil }, timeout: 5, "confirm 提示")
    XCTAssertEqual(runtime.dialogQueue.current?.originHost, expectedOrigin)
    runtime.dialogQueue.respondToCurrent(.ok(promptText: nil))
    pumpMain(until: { runtime.dialogQueue.current != nil }, timeout: 5, "prompt 提示")
    runtime.dialogQueue.respondToCurrent(.ok(promptText: "custom"))
    pumpMain(until: { okResult != nil }, timeout: 5, "confirm/prompt OK 応答完了")
    XCTAssertEqual(okResult, #"{"c":true,"p":"custom"}"#)
  }

  private func assertLifecycleAndNormalizedPendingMatch(
    session: BrowserSession, runtime: BrowserTabRuntime, nextURL: URL
  ) {
    runtime.dialogQueue.enqueue(kind: .alert(message: "s"), originHost: "127.0.0.1") { _ in }
    runtime.dialogQueue.respondToCurrent(.ok(promptText: nil), suppressFurther: true)
    XCTAssertTrue(runtime.dialogQueue.suppressDialogsForCurrentDocument)
    loadAndWait(runtime, url: nextURL)
    XCTAssertFalse(
      runtime.dialogQueue.suppressDialogsForCurrentDocument, "別文書 didCommit で抑止がリセットされる")

    var cancelledByStop = false
    runtime.dialogQueue.enqueue(kind: .alert(message: "stop"), originHost: "127.0.0.1") {
      if $0 == .cancel { cancelledByStop = true }
    }
    session.stop(flushingActiveTab: false)
    XCTAssertTrue(cancelledByStop, "session.stop で待機中ダイアログを解放する")

    XCTAssertTrue(
      BrowserTabRuntime.urlsMatchNormalized(
        URL(string: "https://example.com"), URL(string: "https://example.com/")))
    XCTAssertTrue(
      BrowserTabRuntime.urlsMatchNormalized(
        URL(string: "https://EXAMPLE.COM:443/a#top"), URL(string: "https://example.com/a#top")))
    XCTAssertFalse(
      BrowserTabRuntime.urlsMatchNormalized(
        URL(string: "https://example.com/a#one"), URL(string: "https://example.com/a#two")))
  }

  private static let crossIframeDialogHTML = """
    <!doctype html><script>
    window.addEventListener('message', () => {
      const res = { c: confirm('cross'), p: prompt('cross', 'x') };
      parent.postMessage(JSON.stringify({ from: 'cross', res }), '*');
    });
    </script>
    """

  private static func mainIframeDialogHTML(crossURL: String) -> String {
    """
    <!doctype html>
    <iframe id="cross" src="\(crossURL)"></iframe>
    <iframe id="sand" sandbox="allow-scripts allow-modals" srcdoc="
      <script>
      window.addEventListener('message', () => {
        const res = { c: confirm('sand'), p: prompt('sand', 's') };
        parent.postMessage(JSON.stringify({ from: 'sand', res }), '*');
      });
      </script>"></iframe>
    <script>
    window.__msgs = {};
    window.addEventListener('message', e => {
      const parsed = JSON.parse(e.data);
      window.__msgs[parsed.from] = parsed.res;
    });
    </script>
    """
  }
}
