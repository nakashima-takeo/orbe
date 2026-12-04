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
      "/same": Self.sameIframeDialogHTML,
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

    let mainURL = mainServer.url(for: "/main")
    let expectedOrigin = BrowserURLInput.siteHostKey(for: mainURL)
    let runtime = try openAndLoad(session, url: mainURL)

    // 1. 提示不可時は実 WKUIDelegate 経由で alert / confirm / prompt の 3 種すべてを即キャンセル応答する。
    let deniedResult = evalString(
      runtime.webView,
      "JSON.stringify({ a: (alert('no'), true), c: confirm('no'), p: prompt('no', 'd') })")
    XCTAssertEqual(deniedResult, #"{"a":true,"c":false,"p":null}"#, "提示不可時は 3 種とも即キャンセル応答する")
    XCTAssertNil(runtime.dialogQueue.current)

    // 2. 提示許可中でもクロスオリジン・sandbox(opaque) iframe は 3 種即遮断し、対の同一オリジン iframe は許可。
    canPresent = true
    assertCrossOriginAndSandboxIframesBlocked(in: runtime)
    assertSameOriginIframeConfirmAllowed(in: runtime, expectedOrigin: expectedOrigin)

    // 3. メインフレームの confirm OK (true) と prompt OK (編集文字列) の実応答。
    assertMainFrameConfirmAndPromptOK(in: runtime, expectedOrigin: expectedOrigin)

    // 4. 4 ライフサイクル境界（didCommit・WebContent 異常終了・invalidate・stop）と未開始正規化一致。
    try assertLifecycleAndNormalizedPendingMatch(
      session: session, runtime: runtime, mainURL: mainURL, nextURL: mainServer.url(for: "/next"))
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
      #"{"a":true,"c":false,"p":null}"#, "クロスオリジン iframe の 3 種ダイアログを遮断する")
    XCTAssertEqual(
      evalString(runtime.webView, "JSON.stringify(window.__msgs.sand)"),
      #"{"a":true,"c":false,"p":null}"#, "sandbox opaque iframe の 3 種ダイアログを遮断する")
    XCTAssertNil(runtime.dialogQueue.current)
  }

  private func assertSameOriginIframeConfirmAllowed(
    in runtime: BrowserTabRuntime, expectedOrigin: String?
  ) {
    runtime.webView.evaluateJavaScript(
      "document.getElementById('same').contentWindow.postMessage('go', '*')",
      completionHandler: nil)
    pumpMain(until: { runtime.dialogQueue.current != nil }, timeout: 5, "同一オリジン iframe confirm 提示")
    XCTAssertEqual(runtime.dialogQueue.current?.originHost, expectedOrigin)
    runtime.dialogQueue.respondToCurrent(.ok(promptText: nil))
    pumpMain(
      until: {
        self.evalString(runtime.webView, "JSON.stringify(window.__msgs.same ?? null)") != "null"
      },
      timeout: 5, "同一オリジン iframe confirm 応答到達")
    XCTAssertEqual(
      evalString(runtime.webView, "JSON.stringify(window.__msgs.same)"),
      #"{"c":true}"#, "対の確かめ: 同一オリジン iframe の confirm は許可され OK 応答が届く")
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
    session: BrowserSession, runtime: BrowserTabRuntime, mainURL: URL, nextURL: URL
  ) throws {
    // 1. didCommit: 待機中 active + pending の両方を .cancel 解放し、別文書遷移で抑止フラグもリセットする。
    var didCommitCancelled: [BrowserJSDialogResponse] = []
    runtime.dialogQueue.enqueue(kind: .alert(message: "c1"), originHost: "127.0.0.1") {
      didCommitCancelled.append($0)
    }
    runtime.dialogQueue.enqueue(kind: .confirm(message: "c2"), originHost: "127.0.0.1") {
      didCommitCancelled.append($0)
    }
    loadAndWait(runtime, url: nextURL)
    XCTAssertEqual(didCommitCancelled, [.cancel, .cancel], "didCommit で待機ダイアログ全件を解放する")
    XCTAssertNil(runtime.dialogQueue.current)

    runtime.dialogQueue.enqueue(kind: .alert(message: "s"), originHost: "127.0.0.1") { _ in }
    runtime.dialogQueue.respondToCurrent(.ok(promptText: nil), suppressFurther: true)
    XCTAssertTrue(runtime.dialogQueue.suppressDialogsForCurrentDocument)
    loadAndWait(runtime, url: mainURL)
    XCTAssertFalse(
      runtime.dialogQueue.suppressDialogsForCurrentDocument, "別文書 didCommit で抑止がリセットされる")

    // 2. WebContent 異常終了: active + pending を即解放する。
    var terminatedCancelled: [BrowserJSDialogResponse] = []
    runtime.dialogQueue.enqueue(kind: .alert(message: "t1"), originHost: "127.0.0.1") {
      terminatedCancelled.append($0)
    }
    runtime.dialogQueue.enqueue(kind: .alert(message: "t2"), originHost: "127.0.0.1") {
      terminatedCancelled.append($0)
    }
    runtime.webViewWebContentProcessDidTerminate(runtime.webView)
    XCTAssertEqual(
      terminatedCancelled, [.cancel, .cancel], "WebContent 異常終了で待機ダイアログ全件を解放する")
    XCTAssertNil(runtime.dialogQueue.current)

    // 3. runtime.invalidate()（タブ閉鎖経由）: active + pending を即解放する。
    let extraRuntime = try openAndLoad(session, url: nextURL)
    var closedCancelled: [BrowserJSDialogResponse] = []
    extraRuntime.dialogQueue.enqueue(kind: .alert(message: "i1"), originHost: "127.0.0.1") {
      closedCancelled.append($0)
    }
    extraRuntime.dialogQueue.enqueue(kind: .alert(message: "i2"), originHost: "127.0.0.1") {
      closedCancelled.append($0)
    }
    XCTAssertTrue(session.closeTab(extraRuntime.tabId, recordClosed: false))
    XCTAssertEqual(
      closedCancelled, [.cancel, .cancel], "タブ閉鎖（invalidate）で待機ダイアログ全件を解放する")
    XCTAssertNil(extraRuntime.dialogQueue.current)

    // 4. session.stop: 残存タブの active + pending を即解放する。
    var stopCancelled: [BrowserJSDialogResponse] = []
    runtime.dialogQueue.enqueue(kind: .alert(message: "stop1"), originHost: "127.0.0.1") {
      stopCancelled.append($0)
    }
    runtime.dialogQueue.enqueue(kind: .alert(message: "stop2"), originHost: "127.0.0.1") {
      stopCancelled.append($0)
    }
    session.stop(flushingActiveTab: false)
    XCTAssertEqual(stopCancelled, [.cancel, .cancel], "session.stop で待機中ダイアログ全件を解放する")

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
      const res = { a: (alert('cross'), true), c: confirm('cross'), p: prompt('cross', 'x') };
      parent.postMessage(JSON.stringify({ from: 'cross', res }), '*');
    });
    </script>
    """

  private static let sameIframeDialogHTML = """
    <!doctype html><script>
    window.addEventListener('message', () => {
      const res = { c: confirm('same') };
      parent.postMessage(JSON.stringify({ from: 'same', res }), '*');
    });
    </script>
    """

  private static func mainIframeDialogHTML(crossURL: String) -> String {
    """
    <!doctype html>
    <iframe id="cross" src="\(crossURL)"></iframe>
    <iframe id="same" src="/same"></iframe>
    <iframe id="sand" sandbox="allow-scripts allow-modals" srcdoc="
      <script>
      window.addEventListener('message', () => {
        const res = { a: (alert('sand'), true), c: confirm('sand'), p: prompt('sand', 's') };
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
