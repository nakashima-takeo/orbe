import AppKit
import OrbeTestSupport
import WebKit
import XCTest

@testable import Orbe

/// `BrowserFindController` のスクロール追従（可視内非スクロール・`window.scrollY`・入れ子コンテナ＋Shadow DOM 越え）、
/// 開中再 `⌘F` 位置保持、プロファイル／クロスオリジン隔離と `adoptedStyleSheets` 除去、
/// BFCache `pagehide` 消去、および未確定時「一致なし」表示抑止を守る。
extension BrowserFindControllerTests {
  /// 非ゼロサイズ `WKWebView` で可視内非スクロール・`window.scrollY` 追従・入れ子コンテナ＋Shadow DOM 越え・
  /// 開中再 `open(for:)` による一致位置およびスクロール位置保持を守る。
  func testFindScrollsIntoViewAcrossWindowNestedContainersAndShadowDOM() throws {
    let server = try LocalLoopbackHTTPServer(routes: ["/scroll": Self.scrollTestHTML])
    defer { server.stop() }

    let runtime = makeRuntime()
    defer { runtime.invalidate() }
    hostWebView(runtime.webView, size: NSSize(width: 600, height: 400))
    loadAndWait(runtime, url: server.url(for: "/scroll"))
    XCTAssertEqual(evalInt(runtime.webView, "window.innerHeight"), 400, "前提: 非ゼロ viewport")

    // 1. 可視内一致は不要なスクロールを起こさない（0 でなく 20 に置いてクランプ偶然一致を排除）。
    evalVoid(runtime.webView, "window.scrollTo(0, 20);")
    let controller = BrowserFindController()
    controller.open(for: runtime.webView, committedURL: runtime.committedURL)
    updateQueryAndWait(controller, "target-item")
    XCTAssertEqual(controller.totalMatches, 3)
    XCTAssertEqual(controller.displayCurrentNumber, 1)
    XCTAssertEqual(
      evalDouble(runtime.webView, "window.scrollY"), 20, accuracy: 1, "可視内一致はスクロールしない")

    // 2. 画面外 2 件目へ移動すると window.scrollY が追従し、開中再 open(for:) でも位置を保持する。
    stepAndWait(controller, forward: true)
    XCTAssertEqual(controller.displayCurrentNumber, 2)
    let scrollAtSecond = evalDouble(runtime.webView, "window.scrollY")
    XCTAssertGreaterThan(scrollAtSecond, 500, "画面外の 2 件目へ window.scrollY が追従する")
    XCTAssertTrue(
      evalBool(
        runtime.webView,
        "(() => { const r = document.getElementById('hit2').getBoundingClientRect(); "
          + "return r.top >= 12 && r.bottom <= window.innerHeight - 12; })()"))

    let tokenBeforeReopen = controller.focusToken
    controller.open(for: runtime.webView, committedURL: runtime.committedURL)
    XCTAssertGreaterThan(controller.focusToken, tokenBeforeReopen)
    XCTAssertEqual(controller.displayCurrentNumber, 2)
    XCTAssertTrue(controller.hasSettledResult)
    nextTurn()
    XCTAssertEqual(controller.displayCurrentNumber, 2, "開中再 ⌘F で一致位置が 1 件目へ巻き戻らない")
    XCTAssertEqual(
      evalDouble(runtime.webView, "window.scrollY"), scrollAtSecond, accuracy: 1,
      "開中再 ⌘F でスクロール位置も維持される")

    // 3. 3 件目は Shadow DOM 内スクロールコンテナ＋外側スクロールコンテナ＋window の 3 階層を越えて追従。
    assertNestedShadowScroll(
      controller: controller, webView: runtime.webView, minWindowY: scrollAtSecond + 500)
  }

  /// プロファイル跨ぎの `query` リセット、同一オリジン自動再検索対クロスオリジン自動再検索抑止、
  /// および `close()` 時の `document`/`shadowRoot` `adoptedStyleSheets` 除去（ページ既存シート保全）を守る。
  func testFindIsolatesProfilesAndCrossOriginAutoSearchAndCleansStyleSheets() throws {
    let serverA = try LocalLoopbackHTTPServer(routes: [
      "/a1": Self.styledShadowHTML,
      "/a2": "<!doctype html><body><p>needle on same origin</p></body>",
    ])
    let serverB = try LocalLoopbackHTTPServer(routes: [
      "/b": "<!doctype html><body><p>needle on cross origin</p></body>"
    ])
    defer {
      serverA.stop()
      serverB.stop()
    }

    let registry = BrowserDataStoreRegistry()
    let (profileA, profileB) = (UUID(), UUID())
    let runtimeA1 = makeRuntime(profileId: profileA, registry: registry)
    let runtimeA2 = makeRuntime(profileId: profileA, registry: registry)
    let runtimeB = makeRuntime(profileId: profileB, registry: registry)
    defer {
      runtimeA1.invalidate()
      runtimeA2.invalidate()
      runtimeB.invalidate()
    }
    loadAndWait(runtimeA1, url: serverA.url(for: "/a1"))
    loadAndWait(runtimeA2, url: serverA.url(for: "/a2"))
    loadAndWait(runtimeB, url: serverA.url(for: "/a1"))

    let controller = BrowserFindController()
    assertStyleSheetCleanupOnClose(controller: controller, runtime: runtimeA1)

    // 2. 同一プロファイル・同一オリジンの別タブは自動再検索される（陽性の対テスト）。
    controller.open(for: runtimeA2.webView, committedURL: runtimeA2.committedURL)
    pumpMain(
      until: { controller.totalMatches == 1 && controller.hasSettledResult }, timeout: 5,
      "同一プロファイル・同一オリジンでは保持クエリが自動再検索される")

    // 3. クロスオリジン遷移（handleDidFinish）では query を保持しつつ自動再検索を抑止し、手動 Enter は通る。
    assertCrossOriginFinishAndReopenIsolation(
      controller: controller, runtimeA1: runtimeA1, runtimeA2: runtimeA2,
      crossURL: serverB.url(for: "/b"))

    // 4. 別プロファイルでは同一 URL でも query 自体をリセットする。
    controller.close()
    controller.open(for: runtimeB.webView, committedURL: runtimeB.committedURL)
    XCTAssertEqual(controller.query, "", "別プロファイルでは同一 URL でも query をリセットする")
    XCTAssertEqual(controller.totalMatches, 0)
    XCTAssertFalse(controller.hasSettledResult)
    XCTAssertFalse(hasHighlights(in: runtimeB.webView))
  }

  /// 検索バーを開いたまま別ページへ遷移→閉鎖→「戻る」の BFCache 復元時、
  /// `pagehide` によりハイライトと `adoptedStyleSheets` が消去済みであることを守る。
  func testFindPageHideClearsHighlightsAndStyleSheetsOnBFCacheRestore() throws {
    let server = try LocalLoopbackHTTPServer(routes: [
      "/a": Self.styledShadowHTML,
      "/b": "<!doctype html><body><p>page b</p></body>",
    ])
    defer { server.stop() }

    let runtime = makeRuntime()
    defer { runtime.invalidate() }
    hostWebView(runtime.webView)
    loadAndWait(runtime, url: server.url(for: "/a"))

    let controller = BrowserFindController()
    controller.open(for: runtime.webView, committedURL: runtime.committedURL)
    updateQueryAndWait(controller, "needle")
    XCTAssertEqual(controller.totalMatches, 2)
    XCTAssertTrue(hasHighlights(in: runtime.webView))
    XCTAssertEqual(evalInt(runtime.webView, "document.adoptedStyleSheets.length"), 2)

    loadAndWait(runtime, url: server.url(for: "/b"))
    controller.close()
    var backFinished = false
    runtime.onNavigationFinish = { backFinished = true }
    runtime.goBack()
    pumpMain(until: { backFinished }, timeout: 5, "戻る遷移完了")

    XCTAssertTrue(
      evalBool(runtime.webView, "window.__bfcacheRestored === true"),
      "前提: BFCache から復元されたページで検証する（通常再読込の空振りを防ぐ）")
    XCTAssertFalse(hasHighlights(in: runtime.webView), "pagehide によりハイライトが残留しない")
    XCTAssertEqual(evalInt(runtime.webView, "document.adoptedStyleSheets.length"), 1)
    XCTAssertEqual(
      evalInt(
        runtime.webView, "document.getElementById('sh').shadowRoot.adoptedStyleSheets.length"),
      1)
  }

  /// 応答待ち・クロスオリジン未検索等の未確定中は `hasSettledResult == false` かつ
  /// `BrowserFindBarView` に「一致なし」を描画せず、0 件確定後のみ描画することを守る。
  func testFindSuppressesNoMatchIndicatorUntilSettled() throws {
    let serverA = try LocalLoopbackHTTPServer(routes: [
      "/a": "<!doctype html><body><p>hi</p></body>"
    ])
    let serverB = try LocalLoopbackHTTPServer(routes: [
      "/b": "<!doctype html><body><p>yo</p></body>"
    ])
    defer {
      serverA.stop()
      serverB.stop()
    }

    let registry = BrowserDataStoreRegistry()
    let profileId = UUID()
    let runtimeA = makeRuntime(profileId: profileId, registry: registry)
    let runtimeB = makeRuntime(profileId: profileId, registry: registry)
    defer {
      runtimeA.invalidate()
      runtimeB.invalidate()
    }
    loadAndWait(runtimeA, url: serverA.url(for: "/a"))
    loadAndWait(runtimeB, url: serverB.url(for: "/b"))

    let controller = BrowserFindController()
    controller.open(for: runtimeA.webView, committedURL: runtimeA.committedURL)
    XCTAssertFalse(controller.hasSettledResult)

    var done1 = false
    controller.updateQuery("missing-one") { done1 = true }
    XCTAssertFalse(controller.hasSettledResult, "初回検索の応答待ち中は未確定")
    pumpMain(until: { done1 }, timeout: 5, "初回検索完了")
    XCTAssertTrue(controller.hasSettledResult)

    var done2 = false
    controller.updateQuery("missing-two") { done2 = true }
    XCTAssertFalse(controller.hasSettledResult, "0 件からの再検索待ち中は未確定へ戻る")
    pumpMain(until: { done2 }, timeout: 5, "再検索完了")
    XCTAssertTrue(controller.hasSettledResult)

    var done3 = false
    controller.findNext { done3 = true }
    XCTAssertFalse(controller.hasSettledResult, "0 件からの findNext 待ち中も未確定へ戻る")
    pumpMain(until: { done3 }, timeout: 5, "findNext 完了")
    XCTAssertTrue(controller.hasSettledResult)

    // クロスオリジン別タブで open(for:committedURL:) した未確定状態と確定後を実描画比較する。
    controller.close()
    controller.open(for: runtimeB.webView, committedURL: runtimeB.committedURL)
    XCTAssertEqual(controller.query, "missing-two")
    XCTAssertFalse(controller.hasSettledResult)

    let actions = BrowserFindBarActions()
    actions.canFocusInput = { false }
    let host = BrowserFindBarHost(
      rootView: BrowserFindBarView(
        controller: controller, localization: LocalizationStore(language: .ja), actions: actions))
    host.frame = NSRect(x: 0, y: 0, width: 360, height: Theme.Layout.browserFindBarHeight)
    let unsettledRep = try renderFindBarSnapshot(host)

    stepAndWait(controller, forward: true)
    XCTAssertEqual(controller.totalMatches, 0)
    XCTAssertTrue(controller.hasSettledResult)
    let settledRep = try renderFindBarSnapshot(host)
    let settledRepAgain = try renderFindBarSnapshot(host)

    XCTAssertTrue(
      bitmapHasDiff(unsettledRep, settledRep),
      "未確定時は「一致なし」を抑止し、0 件確定後のみ描画されるため 2 状態にピクセル差分が出る")
    XCTAssertFalse(bitmapHasDiff(settledRep, settledRepAgain), "同一状態の再描画は決定的で差分 0")
  }

  // MARK: - 補助

  private static let scrollTestHTML = """
    <!doctype html><html><body style='margin:0;'>
      <div style='height:60px'></div>
      <p id='hit1' style='margin:0;height:20px'>target-item one</p>
      <div style='height:1000px'></div>
      <p id='hit2' style='margin:0;height:20px'>target-item two</p>
      <div style='height:1000px'></div>
      <div id='outer-box' style='overflow-y:auto;height:220px;border:1px solid #888'>
        <div style='height:500px'></div>
        <div id='shadow-host'><span id='slot-hit'>target-item three</span></div>
        <div style='height:300px'></div>
      </div>
      <div style='height:400px'></div>
      <script>
        const root = document.getElementById('shadow-host').attachShadow({ mode: 'open' });
        root.innerHTML =
          '<div id="inner-box" style="overflow-y:auto;height:140px">'
          + '<div style="height:400px"></div><slot></slot><div style="height:200px"></div></div>';
      </script>
    </body></html>
    """

  private static let styledShadowHTML = """
    <!doctype html><html><body>
      <p>needle in page</p><div id='sh'></div>
      <script>
        window.__bfcacheRestored = false;
        window.addEventListener('pageshow', (e) => { if (e.persisted) window.__bfcacheRestored = true; });
        const s1 = new CSSStyleSheet(); s1.replaceSync('p { color: inherit; }');
        document.adoptedStyleSheets = [s1];
        const root = document.getElementById('sh').attachShadow({ mode: 'open' });
        const s2 = new CSSStyleSheet(); s2.replaceSync('span { color: inherit; }');
        root.adoptedStyleSheets = [s2];
        root.innerHTML = '<span>needle shadow</span>';
      </script>
    </body></html>
    """

  private func assertNestedShadowScroll(
    controller: BrowserFindController, webView: WKWebView, minWindowY: Double
  ) {
    stepAndWait(controller, forward: true)
    XCTAssertEqual(controller.displayCurrentNumber, 3)
    XCTAssertGreaterThan(
      evalDouble(
        webView,
        "document.getElementById('shadow-host').shadowRoot.getElementById('inner-box').scrollTop"),
      100, "Shadow DOM 内の内側コンテナがスクロールする")
    XCTAssertGreaterThan(
      evalDouble(webView, "document.getElementById('outer-box').scrollTop"), 100,
      "Shadow DOM 境界を越えて外側コンテナもスクロールする")
    XCTAssertGreaterThan(
      evalDouble(webView, "window.scrollY"), minWindowY, "入れ子コンテナ外側の window もスクロールする")
    XCTAssertTrue(
      evalBool(
        webView,
        "(() => { const r = document.getElementById('slot-hit').getBoundingClientRect(); "
          + "return r.top >= 0 && r.bottom <= window.innerHeight; })()"),
      "3 階層スクロール後に対象がビューポート内に収まる")
  }

  private func assertStyleSheetCleanupOnClose(
    controller: BrowserFindController, runtime: BrowserTabRuntime
  ) {
    let webView = runtime.webView
    controller.open(for: webView, committedURL: runtime.committedURL)
    updateQueryAndWait(controller, "needle")
    XCTAssertEqual(controller.totalMatches, 2)
    XCTAssertEqual(evalInt(webView, "document.adoptedStyleSheets.length"), 2)
    XCTAssertEqual(
      evalInt(webView, "document.getElementById('sh').shadowRoot.adoptedStyleSheets.length"), 2)
    controller.close()
    pumpMain(
      until: {
        self.evalInt(webView, "document.adoptedStyleSheets.length") == 1
          && self.evalInt(
            webView, "document.getElementById('sh').shadowRoot.adoptedStyleSheets.length") == 1
      }, timeout: 5, "close() 後に document/shadowRoot の Orbe シートが除去されページ既存シートのみ残る")
  }

  private func assertCrossOriginFinishAndReopenIsolation(
    controller: BrowserFindController, runtimeA1: BrowserTabRuntime,
    runtimeA2: BrowserTabRuntime, crossURL: URL
  ) {
    var crossFinished = false
    runtimeA2.onDidCommitDocument = { _ in controller.handleDidCommit(for: runtimeA2.webView) }
    runtimeA2.onNavigationFinish = {
      controller.handleDidFinish(for: runtimeA2.webView, committedURL: runtimeA2.committedURL)
      crossFinished = true
    }
    runtimeA2.load(crossURL)
    pumpMain(until: { crossFinished }, timeout: 5, "クロスオリジン遷移完了")
    XCTAssertFalse(hasHighlights(in: runtimeA2.webView), "クロスオリジン遷移で自動検索・ハイライトしない")
    nextTurn()
    XCTAssertEqual(controller.query, "needle")
    XCTAssertEqual(controller.totalMatches, 0)
    XCTAssertFalse(controller.hasSettledResult)
    stepAndWait(controller, forward: true)
    XCTAssertEqual(controller.totalMatches, 1, "手動実行ならクロスオリジン先でも検索できる")

    // step 完了で確定した lastSearchOrigin により、同一オリジン runtimeA2 の再 open で自動再検索が発火する。
    controller.close()
    controller.open(for: runtimeA2.webView, committedURL: runtimeA2.committedURL)
    pumpMain(
      until: { controller.totalMatches == 1 && controller.hasSettledResult }, timeout: 5,
      "step で確定したオリジンと一致する再 open で自動再検索が発火する")
    XCTAssertTrue(hasHighlights(in: runtimeA2.webView))

    controller.close()
    controller.open(for: runtimeA1.webView, committedURL: runtimeA1.committedURL)
    XCTAssertFalse(hasHighlights(in: runtimeA1.webView), "別オリジンタブ再 open でも自動検索しない")
    nextTurn()
    XCTAssertEqual(controller.query, "needle")
    XCTAssertFalse(controller.hasSettledResult)
  }

  private func renderFindBarSnapshot(_ host: BrowserFindBarHost) throws -> NSBitmapImageRep {
    host.layoutSubtreeIfNeeded()
    let width = Int(host.bounds.width)
    let height = Int(host.bounds.height)
    let rep = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: width * 4, bitsPerPixel: 32))
    rep.size = host.bounds.size
    host.cacheDisplay(in: host.bounds, to: rep)
    return rep
  }

  private func bitmapHasDiff(_ lhs: NSBitmapImageRep, _ rhs: NSBitmapImageRep) -> Bool {
    let width = min(lhs.pixelsWide, rhs.pixelsWide)
    let height = min(lhs.pixelsHigh, rhs.pixelsHigh)
    guard let lBase = lhs.bitmapData, let rBase = rhs.bitmapData else { return false }
    for y in 0..<height {
      let lRow = UnsafeRawPointer(lBase.advanced(by: y * lhs.bytesPerRow))
      let rRow = UnsafeRawPointer(rBase.advanced(by: y * rhs.bytesPerRow))
      for x in 0..<width
      where lRow.loadUnaligned(fromByteOffset: x * 4, as: UInt32.self)
        != rRow.loadUnaligned(fromByteOffset: x * 4, as: UInt32.self)
      {
        return true
      }
    }
    return false
  }
}
