import AppKit
import OrbeTestSupport
import WebKit
import XCTest

@testable import Orbe

/// `⌘F` ページ内検索コントローラ（`BrowserFindController`）の隔離ワールド実行・DOM 非改変・
/// インライン跨ぎ一致・空白折畳み・オープン Shadow DOM・ブロック境界/非表示除外・スクロール追従・
/// 前後循環・上限 2000 件・プロファイル/オリジン隔離・BFCache 消去・世代競合ガード・未確定表示抑止を守る。
///
/// 壊れると何が起きるか。改行や `<span>` 分割を跨ぐ語句がヒットしない、非表示要素や未投影 Light DOM が
/// 幽霊一致する、画面外の一致へスクロール追従しない、別プロファイル・別オリジンへ検索語が自動露出する、
/// あるいは閉鎖・BFCache 復帰後もハイライトやスタイルシートがページへ残留する。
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
    controller.open(for: runtime.webView, committedURL: runtime.committedURL)
    updateQueryAndWait(controller, "orbe")

    // 一致対象は 3 件のみ: #inline の <span>+<b> 跨ぎ、open shadowRoot 内、#tail（大小文字無視）。
    XCTAssertEqual(controller.totalMatches, 3)
    XCTAssertEqual(controller.displayCurrentNumber, 1)
    XCTAssertFalse(controller.isTruncated)
    XCTAssertEqual(
      evalInt(runtime.webView, "document.querySelectorAll('*').length"), initialNodeCount,
      "CSS Custom Highlight API は DOM を改変しない")
    XCTAssertTrue(
      evalBool(
        runtime.webView, "typeof window[Symbol.for('orbe.browser.find')] === 'undefined'"),
      "検索状態は隔離ワールドに閉じ、ページ側 window を汚さない")
    assertBothHighlightsAndCurrentMatchRange(in: runtime.webView, expectedIndex: 0)

    // 次へ / 前へ循環（1 -> 2 -> 3 -> 1 -> 3）の毎回で all/current 双方と現在一致 Range 一致を検証する。
    stepAndWait(controller, forward: true)
    XCTAssertEqual(controller.displayCurrentNumber, 2)
    assertBothHighlightsAndCurrentMatchRange(in: runtime.webView, expectedIndex: 1)
    stepAndWait(controller, forward: true)
    XCTAssertEqual(controller.displayCurrentNumber, 3)
    assertBothHighlightsAndCurrentMatchRange(in: runtime.webView, expectedIndex: 2)
    stepAndWait(controller, forward: true)
    XCTAssertEqual(controller.displayCurrentNumber, 1, "末尾から先頭へ循環する")
    assertBothHighlightsAndCurrentMatchRange(in: runtime.webView, expectedIndex: 0)
    stepAndWait(controller, forward: false)
    XCTAssertEqual(controller.displayCurrentNumber, 3, "先頭から末尾へ循環する")
    assertBothHighlightsAndCurrentMatchRange(in: runtime.webView, expectedIndex: 2)

    // 閉鎖でハイライトを消去し件数を 0 リセットする（クエリ文字列自体は保持）。
    controller.close()
    XCTAssertFalse(controller.isOpen)
    XCTAssertEqual(controller.totalMatches, 0)
    XCTAssertEqual(controller.query, "orbe")
    pumpMain(
      until: { !self.hasHighlights(in: runtime.webView) }, timeout: 5,
      "閉鎖後に CSS.highlights が消去される")
  }

  /// 上限 2000 件超過時の `isTruncated`、同一タブ別文書遷移時の未確定 0 リセット→完了後自動再検索、
  /// および連続クエリ・`close()` による `findGeneration` 競合破棄を決定論的に守る。
  func testFindTruncationNavigationReSearchAndGenerationGuard() throws {
    let many = String(repeating: "needle ", count: BrowserFindController.maxMatches + 40)
    let server = try LocalLoopbackHTTPServer(routes: [
      "/many": "<!doctype html><html><body><p>\(many) unique-tail</p></body></html>",
      "/two": "<!doctype html><html><body><p>needle one and needle two</p></body></html>",
    ])
    defer { server.stop() }

    let runtime = makeRuntime()
    defer { runtime.invalidate() }
    let controller = BrowserFindController()

    loadAndWait(runtime, url: server.url(for: "/many"))
    controller.open(for: runtime.webView, committedURL: runtime.committedURL)
    updateQueryAndWait(controller, "needle")
    XCTAssertEqual(controller.totalMatches, BrowserFindController.maxMatches)
    XCTAssertTrue(controller.isTruncated, "上限超過時は truncated になる")
    XCTAssertTrue(controller.hasSettledResult)

    // 1. 空クエリ遷移: 件数・フラグリセット、ハイライト/adoptedStyleSheets 消去、進行中検索の世代破棄。
    assertEmptyQueryResetsStateClearsHighlightsAndDiscardsInFlight(
      controller: controller, runtime: runtime)

    // 2. 連続クエリ競合: 0 件状態から旧検索を投げた直後に新検索を投げ、旧完了時点で上限結果が書かれないこと。
    var firstDone = false
    var secondDone = false
    var totalAtStaleCompletion: Int?
    controller.updateQuery("needle") {
      totalAtStaleCompletion = controller.totalMatches
      firstDone = true
    }
    controller.updateQuery("unique-tail") { secondDone = true }
    pumpMain(until: { firstDone && secondDone }, timeout: 5, "連続検索の両方が完了する")
    XCTAssertNotEqual(
      totalAtStaleCompletion, BrowserFindController.maxMatches,
      "旧世代検索の完了コールバックで上限件数が書き戻されない")
    XCTAssertEqual(controller.totalMatches, 1)
    XCTAssertTrue(controller.hasSettledResult)

    // 3. close()・handleDidCommit・連続 findNext による findGeneration 競合破棄。
    assertCloseDiscardsInFlightFindResults(controller: controller, runtime: runtime)
    assertDidCommitAndConsecutiveStepGenerationGuards(controller: controller, runtime: runtime)

    // 3. 同一タブ同オリジン別文書遷移: didCommit で未確定 0 リセットされ、didFinish で自動再検索される。
    controller.open(for: runtime.webView, committedURL: runtime.committedURL)
    updateQueryAndWait(controller, "needle")
    var didCommitUnsettledZero = false
    runtime.onDidCommitDocument = { _ in
      controller.handleDidCommit(for: runtime.webView)
      didCommitUnsettledZero = controller.totalMatches == 0 && !controller.hasSettledResult
    }
    var navFinished = false
    runtime.onNavigationFinish = {
      controller.handleDidFinish(for: runtime.webView, committedURL: runtime.committedURL)
      navFinished = true
    }
    runtime.load(server.url(for: "/two"))
    pumpMain(until: { navFinished && controller.totalMatches == 2 }, timeout: 5, "遷移後に自動再検索される")
    XCTAssertTrue(didCommitUnsettledZero, "didCommit 時点で未確定の 0 件へリセットされる")
    XCTAssertFalse(controller.isTruncated)
    XCTAssertTrue(controller.hasSettledResult)
  }

  private func assertCloseDiscardsInFlightFindResults(
    controller: BrowserFindController, runtime: BrowserTabRuntime
  ) {
    var searchStaleDone = false
    controller.updateQuery("needle") { searchStaleDone = true }
    XCTAssertFalse(searchStaleDone, "前提: 非同期検索の完了前に close() を発行する")
    controller.close()
    pumpMain(until: { searchStaleDone }, timeout: 5, "close 後の旧検索完了を待つ")
    XCTAssertFalse(controller.isOpen)
    XCTAssertEqual(controller.totalMatches, 0)
    XCTAssertFalse(controller.hasSettledResult)

    controller.open(for: runtime.webView, committedURL: runtime.committedURL)
    updateQueryAndWait(controller, "unique-tail")
    var stepStaleDone = false
    controller.findNext { stepStaleDone = true }
    XCTAssertFalse(stepStaleDone, "前提: 非同期 step の完了前に close() を発行する")
    controller.close()
    pumpMain(until: { stepStaleDone }, timeout: 5, "close 後の旧 step 完了を待つ")
    XCTAssertFalse(controller.isOpen)
    XCTAssertEqual(controller.totalMatches, 0)
    XCTAssertFalse(controller.hasSettledResult)
  }

  // MARK: - 補助

  func makeRuntime(
    profileId: UUID = UUID(), registry: BrowserDataStoreRegistry? = nil
  ) -> BrowserTabRuntime {
    let store = (registry ?? BrowserDataStoreRegistry()).store(for: profileId)
    return BrowserTabRuntime(tabId: UUID(), profileId: profileId, dataStore: store)
  }

  @discardableResult
  func hostWebView(_ webView: WKWebView, size: NSSize = NSSize(width: 600, height: 400))
    -> OrbeWindowFake
  {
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

  func updateQueryAndWait(_ controller: BrowserFindController, _ query: String) {
    var done = false
    controller.updateQuery(query) { done = true }
    pumpMain(until: { done }, timeout: 5, "検索完了: \(query)")
  }

  func stepAndWait(_ controller: BrowserFindController, forward: Bool) {
    var done = false
    if forward {
      controller.findNext { done = true }
    } else {
      controller.findPrevious { done = true }
    }
    pumpMain(until: { done }, timeout: 5, "検索移動完了")
  }

  func hasHighlights(in webView: WKWebView) -> Bool {
    let checkScript =
      "return Boolean(CSS.highlights && "
      + "(CSS.highlights.has('orbe-find-all') || CSS.highlights.has('orbe-find-current')));"
    return evalBoolInFindWorld(webView, checkScript, description: "highlights 状態取得")
  }

  func evalBoolInFindWorld(
    _ webView: WKWebView, _ script: String, description: String = "Find 隔離ワールド真偽評価"
  ) -> Bool {
    var result: Bool?
    webView.callAsyncJavaScript(
      script, arguments: [:], in: nil, in: BrowserFindController.world
    ) { res in
      DispatchQueue.main.async {
        if case .success(let val) = res, let b = val as? Bool { result = b } else { result = false }
      }
    }
    pumpMain(until: { result != nil }, timeout: 5, description)
    return result ?? false
  }

  func highlightTexts(in webView: WKWebView) -> [String] {
    var texts: [String]?
    let script = """
      const h = CSS.highlights && CSS.highlights.get('orbe-find-all');
      if (!h) return [];
      const out = [];
      for (const r of h) out.push(r.toString());
      return out;
      """
    webView.callAsyncJavaScript(
      script, arguments: [:], in: nil, in: BrowserFindController.world
    ) { res in
      DispatchQueue.main.async {
        if case .success(let val) = res, let arr = val as? [String] {
          texts = arr
        } else {
          texts = []
        }
      }
    }
    pumpMain(until: { texts != nil }, timeout: 5, "ハイライト Range 文字列取得")
    return texts ?? []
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

  func evalDouble(_ webView: WKWebView, _ expr: String) -> Double {
    var value: Double?
    webView.evaluateJavaScript(expr, in: nil, in: .page) { res in
      DispatchQueue.main.async {
        if case .success(let n) = res {
          value = (n as? NSNumber)?.doubleValue ?? .nan
        } else {
          value = .nan
        }
      }
    }
    pumpMain(until: { value != nil }, timeout: 5, "JS 実数評価")
    return value ?? .nan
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

  func evalVoid(_ webView: WKWebView, _ script: String) {
    var done = false
    webView.evaluateJavaScript(script, in: nil, in: .page) { _ in
      DispatchQueue.main.async { done = true }
    }
    pumpMain(until: { done }, timeout: 5, "JS 実行完了")
  }
}
