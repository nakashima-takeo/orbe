import OrbeTestSupport
import WebKit
import XCTest

@testable import Orbe

/// `⌘F` ページ内検索コントローラ（`BrowserFindController`）の隔離ワールド実行・DOM 非改変・
/// インライン跨ぎ一致・オープン Shadow DOM・ブロック境界/非表示除外・前後循環・上限 2000 件・
/// 遷移再検索・世代競合ガード・閉鎖時ハイライト消去を守る。
///
/// 壊れると何が起きるか。シンタックスハイライト等で `<span>` 分割された語句がヒットしない、
/// 非表示要素や `<script>` 内のテキストが誤ヒットする、検索で React/Vue の DOM が壊れる、
/// あるいは閉鎖・タブ切替後もハイライトがページへ残留する。
@MainActor
final class BrowserFindControllerTests: OrbeTestCase {
  /// インライン跨ぎ・オープン Shadow DOM・ブロック境界非跨ぎ・非表示/`SKIP_TAGS` 除外・
  /// 隔離ワールド＆DOM 非改変・前後循環・閉鎖時 `CSS.highlights` 消去を守る。
  func testFindAcrossInlineElementsShadowDOMExclusionsCyclingAndCloseClearsHighlights() throws {
    let html = """
      <!doctype html><html><body>
        <p id='inline'><span>Or</span><b>be</b> Find</p>
        <div id='blockA'>Or</div><div id='blockB'>be</div>
        <p id='br'>Or<br>be</p>
        <p style='display:none'>orbe hidden display</p>
        <p style='visibility:hidden'>orbe hidden visibility</p>
        <textarea>orbe inside textarea</textarea>
        <script>window.__orbeSentinel = "orbe inside script";</script>
        <div id='host'></div>
        <p id='tail'>ORBE tail</p>
        <script>
          const root = document.getElementById('host').attachShadow({ mode: 'open' });
          root.innerHTML = '<span>Or</span><span>be shadow</span>';
        </script>
      </body></html>
      """
    let server = try LocalLoopbackHTTPServer(routes: ["/find": html])
    defer { server.stop() }

    let runtime = makeRuntime()
    defer { runtime.invalidate() }
    loadAndWait(runtime, url: server.url(for: "/find"))
    let initialNodeCount = evalInt(runtime.webView, "document.querySelectorAll('*').length")

    let controller = BrowserFindController()
    controller.open(for: runtime.webView)
    updateQueryAndWait(controller, "orbe")

    // 一致対象は 3 件のみ: #inline の <span>+<b> 跨ぎ、open shadowRoot 内、#tail（大小文字無視）。
    XCTAssertEqual(controller.totalMatches, 3)
    XCTAssertEqual(controller.displayCurrentNumber, 1)
    XCTAssertFalse(controller.isTruncated)
    XCTAssertEqual(
      evalInt(runtime.webView, "document.querySelectorAll('*').length"), initialNodeCount,
      "CSS Custom Highlight API は DOM を改変しない")
    XCTAssertTrue(
      evalBool(runtime.webView, "typeof window.__orbeFind === 'undefined'"),
      "検索状態は隔離ワールドに閉じ、ページ側 window を汚さない")
    XCTAssertTrue(hasHighlights(in: runtime.webView))

    // 次へ / 前へ循環（1 -> 2 -> 3 -> 1 -> 3）。
    stepAndWait(controller, forward: true)
    XCTAssertEqual(controller.displayCurrentNumber, 2)
    stepAndWait(controller, forward: true)
    XCTAssertEqual(controller.displayCurrentNumber, 3)
    stepAndWait(controller, forward: true)
    XCTAssertEqual(controller.displayCurrentNumber, 1, "末尾から先頭へ循環する")
    stepAndWait(controller, forward: false)
    XCTAssertEqual(controller.displayCurrentNumber, 3, "先頭から末尾へ循環する")

    // 閉鎖でハイライトを消去し件数を 0 リセットする（クエリ文字列自体は保持）。
    controller.close()
    XCTAssertFalse(controller.isOpen)
    XCTAssertEqual(controller.totalMatches, 0)
    XCTAssertEqual(controller.query, "orbe")
    pumpMain(
      until: { !self.hasHighlights(in: runtime.webView) }, timeout: 5,
      "閉鎖後に CSS.highlights が消去される")
  }

  /// 上限 2000 件超過時の `isTruncated`、同一タブ別文書遷移時の 0 リセット→完了後自動再検索、
  /// および連続クエリ・閉鎖による `findGeneration` 競合破棄を守る。
  func testFindTruncationNavigationReSearchAndGenerationGuard() throws {
    let many = String(repeating: "needle ", count: BrowserFindController.maxMatches + 40)
    let server = try LocalLoopbackHTTPServer(routes: [
      "/many": "<!doctype html><html><body><p>\(many)</p></body></html>",
      "/two": "<!doctype html><html><body><p>needle one and needle two</p></body></html>",
    ])
    defer { server.stop() }

    let runtime = makeRuntime()
    defer { runtime.invalidate() }
    let controller = BrowserFindController()
    runtime.onDidCommitDocument = { _ in controller.handleDidCommit(for: runtime.webView) }

    loadAndWait(runtime, url: server.url(for: "/many"))
    controller.open(for: runtime.webView)
    updateQueryAndWait(controller, "needle")
    XCTAssertEqual(controller.totalMatches, BrowserFindController.maxMatches)
    XCTAssertTrue(controller.isTruncated, "上限超過時は truncated になる")

    // 連続クエリ競合: 旧検索の完了が後から返っても最新クエリ結果を上書きしない。
    var firstDone = false
    var secondDone = false
    controller.updateQuery("needle") { firstDone = true }
    controller.updateQuery("not-present-xyz") { secondDone = true }
    pumpMain(until: { firstDone && secondDone }, timeout: 5, "連続検索の両方が完了する")
    XCTAssertEqual(controller.totalMatches, 0, "最新クエリの 0 件が旧クエリ結果で上書きされない")

    // 同一タブ別文書遷移: didCommit で 0 リセットされ、didFinish で同じクエリが再検索される。
    updateQueryAndWait(controller, "needle")
    XCTAssertEqual(controller.totalMatches, BrowserFindController.maxMatches)
    var didCommitSawZero = false
    runtime.onDidCommitDocument = { _ in
      controller.handleDidCommit(for: runtime.webView)
      didCommitSawZero = controller.totalMatches == 0
    }
    var navFinished = false
    runtime.onNavigationFinish = {
      controller.handleDidFinish(for: runtime.webView)
      navFinished = true
    }
    runtime.load(server.url(for: "/two"))
    pumpMain(until: { navFinished && controller.totalMatches == 2 }, timeout: 5, "遷移後に自動再検索される")
    XCTAssertTrue(didCommitSawZero, "didCommit 時点で一旦 0 リセットされる")
    XCTAssertFalse(controller.isTruncated)
  }

  // MARK: - 補助

  private func makeRuntime() -> BrowserTabRuntime {
    let store = BrowserDataStoreRegistry().store(for: UUID())
    return BrowserTabRuntime(tabId: UUID(), profileId: UUID(), dataStore: store)
  }

  private func loadAndWait(_ runtime: BrowserTabRuntime, url: URL) {
    var finished = false
    runtime.onNavigationFinish = { finished = true }
    runtime.load(url)
    pumpMain(until: { finished }, timeout: 5, "\(url.path) の読込完了")
  }

  private func updateQueryAndWait(_ controller: BrowserFindController, _ query: String) {
    var done = false
    controller.updateQuery(query) { done = true }
    pumpMain(until: { done }, timeout: 5, "検索完了: \(query)")
  }

  private func stepAndWait(_ controller: BrowserFindController, forward: Bool) {
    var done = false
    if forward {
      controller.findNext { done = true }
    } else {
      controller.findPrevious { done = true }
    }
    pumpMain(until: { done }, timeout: 5, "検索移動完了")
  }

  private func hasHighlights(in webView: WKWebView) -> Bool {
    var result: Bool?
    let checkScript =
      "return Boolean(CSS.highlights && "
      + "(CSS.highlights.has('orbe-find-all') || CSS.highlights.has('orbe-find-current')));"
    webView.callAsyncJavaScript(
      checkScript,
      arguments: [:], in: nil, in: BrowserFindController.world
    ) { res in
      DispatchQueue.main.async {
        if case .success(let val) = res, let b = val as? Bool {
          result = b
        } else {
          result = false
        }
      }
    }
    pumpMain(until: { result != nil }, timeout: 5, "highlights 状態取得")
    return result ?? false
  }

  private func evalInt(_ webView: WKWebView, _ expr: String) -> Int {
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

  private func evalBool(_ webView: WKWebView, _ expr: String) -> Bool {
    var value: Bool?
    webView.evaluateJavaScript(expr, in: nil, in: .page) { res in
      DispatchQueue.main.async {
        if case .success(let b) = res { value = b as? Bool ?? false } else { value = false }
      }
    }
    pumpMain(until: { value != nil }, timeout: 5, "JS 真偽評価")
    return value ?? false
  }
}
