import OrbeTestSupport
import WebKit
import XCTest

@testable import Orbe

/// `BrowserFindController` のハイライト優先度・現在一致 Range 一致、空クエリ・`didCommit`・連続移動の
/// 世代破棄、深ネスト反復走査・大規模テキスト 1 パス解決・上限到達時早期停止、および
/// 一致ルート限定 `adoptedStyleSheets` 装着／0 件デタッチ契約を守る。
extension BrowserFindControllerTests {
  func assertBothHighlightsAndCurrentMatchRange(
    in webView: WKWebView, expectedIndex: Int,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    let script = """
      const allH = CSS.highlights && CSS.highlights.get('orbe-find-all');
      const curH = CSS.highlights && CSS.highlights.get('orbe-find-current');
      if (!allH || !curH) return false;
      if (!(curH.priority > allH.priority)) return false;
      const allRanges = Array.from(allH);
      const curRanges = Array.from(curH);
      if (curRanges.length !== 1) return false;
      const target = allRanges[\(expectedIndex)];
      const cur = curRanges[0];
      if (!target || !cur) return false;
      return cur.startContainer === target.startContainer
        && cur.startOffset === target.startOffset
        && cur.endContainer === target.endContainer
        && cur.endOffset === target.endOffset;
      """
    XCTAssertTrue(
      evalBoolInFindWorld(webView, script, description: "all/current ハイライトと現在一致 Range 照合"),
      "orbe-find-all / orbe-find-current 双方の登録・priority 大小・index=\(expectedIndex) Range 一致を満たす",
      file: file, line: line)
  }

  func assertEmptyQueryResetsStateClearsHighlightsAndDiscardsInFlight(
    controller: BrowserFindController, runtime: BrowserTabRuntime
  ) {
    XCTAssertGreaterThan(controller.totalMatches, 0, "前提: 一致あり状態から空クエリへ遷移する")
    XCTAssertTrue(controller.isTruncated, "前提: 上限超過フラグが立っている")
    XCTAssertTrue(hasHighlights(in: runtime.webView), "前提: ハイライトが登録されている")
    XCTAssertEqual(adoptedStyleSheetCount(in: runtime.webView), 1, "前提: スタイルシートが装着されている")

    updateQueryAndWait(controller, "")
    XCTAssertEqual(controller.totalMatches, 0)
    XCTAssertEqual(controller.displayCurrentNumber, 0)
    XCTAssertFalse(controller.isTruncated)
    XCTAssertFalse(controller.hasSettledResult)
    pumpMain(
      until: {
        !self.hasHighlights(in: runtime.webView)
          && self.adoptedStyleSheetCount(in: runtime.webView) == 0
      }, timeout: 5, "空クエリでハイライトと adoptedStyleSheets が消去される")

    var staleDone = false
    controller.updateQuery("needle") { staleDone = true }
    XCTAssertFalse(staleDone, "前提: 非同期検索の完了前に空クエリを発行する")
    controller.updateQuery("")
    pumpMain(until: { staleDone }, timeout: 5, "空クエリ割り込み後の旧検索完了を待つ")
    XCTAssertEqual(controller.totalMatches, 0, "空クエリ割り込み後に旧検索結果が書き戻されない")
    XCTAssertFalse(controller.hasSettledResult)
    XCTAssertFalse(hasHighlights(in: runtime.webView))
    XCTAssertEqual(adoptedStyleSheetCount(in: runtime.webView), 0)
  }

  func assertDidCommitAndConsecutiveStepGenerationGuards(
    controller: BrowserFindController, runtime: BrowserTabRuntime
  ) {
    // 1. 進行中検索に対する handleDidCommit が旧世代の遅延応答を破棄する。
    controller.open(for: runtime.webView, committedURL: runtime.committedURL)
    var didCommitStaleDone = false
    controller.updateQuery("needle") { didCommitStaleDone = true }
    XCTAssertFalse(didCommitStaleDone, "前提: 非同期検索完了前に handleDidCommit を発行する")
    controller.handleDidCommit(for: runtime.webView)
    pumpMain(until: { didCommitStaleDone }, timeout: 5, "didCommit 割り込み後の旧検索完了を待つ")
    XCTAssertEqual(controller.totalMatches, 0, "handleDidCommit 割り込み後に旧検索結果が書き戻されない")
    XCTAssertFalse(controller.hasSettledResult)

    // 2. 連続 findNext で 1 回目の旧世代応答が中間値へ上書きせず、2 回目完了で最終位置へ進む。
    updateQueryAndWait(controller, "needle")
    XCTAssertEqual(controller.displayCurrentNumber, 1)
    var firstStepDone = false
    var secondStepDone = false
    var displayAtFirstCompletion: Int?
    controller.findNext {
      displayAtFirstCompletion = controller.displayCurrentNumber
      firstStepDone = true
    }
    controller.findNext { secondStepDone = true }
    pumpMain(until: { firstStepDone && secondStepDone }, timeout: 5, "連続 findNext の双方が完了する")
    XCTAssertEqual(
      displayAtFirstCompletion, 1, "連続 findNext の 1 回目旧世代応答は中間値へ更新しない")
    XCTAssertEqual(controller.displayCurrentNumber, 3, "連続 findNext の 2 回目完了で 3 件目へ進む")
  }

  private static let scaleProbeHTML = """
    <!doctype html><html><body>
      <div id='deep-root'></div>
      <pre id='big-pre'></pre>
      <div id='many-host'></div>
      <div id='tail-host'></div>
      <script>
        let cur = document.getElementById('deep-root');
        for (let i = 0; i < 2500; i++) {
          const next = document.createElement('div');
          cur.appendChild(next);
          cur = next;
        }
        cur.textContent = 'deep-leaf';

        const pad = 'x'.repeat(100000);
        document.getElementById('big-pre').textContent = 'big-needle' + pad + 'big-needle' + pad;

        const manyHost = document.getElementById('many-host');
        manyHost.textContent = 'needle '.repeat(\(BrowserFindController.maxMatches + 10));

        const tailHost = document.getElementById('tail-host');
        for (let i = 0; i < 200; i++) {
          const p = document.createElement('p');
          p.className = 'tail-probe';
          p.textContent = 'after-limit-' + i;
          tailHost.appendChild(p);
        }
      </script>
    </body></html>
    """

  /// 深ネスト DOM（2,500 段）の反復走査、大規模単一 `<pre>`（200,000 文字）の 1 パス Range 解決、
  /// および `maxMatches`（2,000 件）到達時の後続ノード走査早期打ち切りを守る。
  func testFindHandlesDeepNestingLargeTextNodeAndStopsWalkingAtMatchLimit() throws {
    let server = try LocalLoopbackHTTPServer(routes: ["/scale": Self.scaleProbeHTML])
    defer { server.stop() }

    let runtime = makeRuntime()
    defer { runtime.invalidate() }
    loadAndWait(runtime, url: server.url(for: "/scale"))

    let controller = BrowserFindController()
    controller.open(for: runtime.webView, committedURL: runtime.committedURL)

    // 1. 2,500 段ネスト DOM でもスタック溢れせず一致する。
    updateQueryAndWait(controller, "deep-leaf")
    XCTAssertEqual(controller.totalMatches, 1)
    XCTAssertEqual(highlightTexts(in: runtime.webView), ["deep-leaf"])

    // 2. 200,000 文字単一 <pre> ノードの先頭・中央後方の双方を正確に Range 解決する。
    updateQueryAndWait(controller, "big-needle")
    XCTAssertEqual(controller.totalMatches, 2)
    XCTAssertEqual(highlightTexts(in: runtime.webView), ["big-needle", "big-needle"])

    // 3. 上限 2,000 件到達時点で DOM 走査を打ち切り、後続の tail-probe 要素へ到達しない。
    XCTAssertTrue(
      evalBoolInFindWorld(
        runtime.webView,
        """
        const orig = window.getComputedStyle;
        window.__orbeTailComputedCount = 0;
        window.getComputedStyle = function(el, pseudo) {
          if (el && el.className === 'tail-probe') window.__orbeTailComputedCount += 1;
          return orig.call(this, el, pseudo);
        };
        return true;
        """))
    updateQueryAndWait(controller, "needle")
    XCTAssertEqual(controller.totalMatches, BrowserFindController.maxMatches)
    XCTAssertTrue(controller.isTruncated)
    XCTAssertTrue(
      evalBoolInFindWorld(runtime.webView, "return window.__orbeTailComputedCount === 0;"),
      "上限到達時点で走査を打ち切り後続ノードの getComputedStyle を実行しない")
  }

  /// 一致が存在する Document / ShadowRoot だけに `adoptedStyleSheets` を装着し、
  /// 非一致ルートへは一切装着せず、別ルート遷移や 0 件結果で旧シートを自動撤去する契約を守る。
  func testFindAttachesAdoptedStyleSheetsOnlyToMatchedRootsAndDetachesOnZeroMatches() throws {
    let html = """
      <!doctype html><html><body>
        <p id='light'>light-only</p>
        <div id='host-hit'></div>
        <div id='host-miss'></div>
        <script>
          const hit = document.getElementById('host-hit').attachShadow({ mode: 'open' });
          hit.innerHTML = '<p>shadow-hit</p>';
          const miss = document.getElementById('host-miss').attachShadow({ mode: 'open' });
          miss.innerHTML = '<p>unrelated</p>';
        </script>
      </body></html>
      """
    let server = try LocalLoopbackHTTPServer(routes: ["/roots": html])
    defer { server.stop() }

    let runtime = makeRuntime()
    defer { runtime.invalidate() }
    loadAndWait(runtime, url: server.url(for: "/roots"))

    let controller = BrowserFindController()
    controller.open(for: runtime.webView, committedURL: runtime.committedURL)

    // 1. 0 件クエリでは document / 各 shadowRoot のいずれにもシートを装着しない。
    updateQueryAndWait(controller, "no-match-anywhere")
    XCTAssertEqual(controller.totalMatches, 0)
    assertRootStyleSheetCounts(in: runtime.webView, doc: 0, hit: 0, miss: 0)

    // 2. shadow-hit 一致時は host-hit の shadowRoot だけに装着する。
    updateQueryAndWait(controller, "shadow-hit")
    XCTAssertEqual(controller.totalMatches, 1)
    assertRootStyleSheetCounts(in: runtime.webView, doc: 0, hit: 1, miss: 0)

    // 3. light-only へ切替えると document へ装着され、host-hit からは撤去される。
    updateQueryAndWait(controller, "light-only")
    XCTAssertEqual(controller.totalMatches, 1)
    assertRootStyleSheetCounts(in: runtime.webView, doc: 1, hit: 0, miss: 0)

    // 4. 再び 0 件クエリへ切替えると document からも撤去される。
    updateQueryAndWait(controller, "no-match-anywhere")
    XCTAssertEqual(controller.totalMatches, 0)
    assertRootStyleSheetCounts(in: runtime.webView, doc: 0, hit: 0, miss: 0)
  }

  private func adoptedStyleSheetCount(in webView: WKWebView) -> Int {
    evalInt(webView, "document.adoptedStyleSheets.length")
  }

  private func assertRootStyleSheetCounts(
    in webView: WKWebView, doc: Int, hit: Int, miss: Int,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertEqual(
      evalInt(webView, "document.adoptedStyleSheets.length"), doc,
      "document.adoptedStyleSheets 件数", file: file, line: line)
    XCTAssertEqual(
      evalInt(webView, "document.getElementById('host-hit').shadowRoot.adoptedStyleSheets.length"),
      hit, "host-hit shadowRoot.adoptedStyleSheets 件数", file: file, line: line)
    XCTAssertEqual(
      evalInt(webView, "document.getElementById('host-miss').shadowRoot.adoptedStyleSheets.length"),
      miss, "host-miss shadowRoot.adoptedStyleSheets 件数", file: file, line: line)
  }
}
