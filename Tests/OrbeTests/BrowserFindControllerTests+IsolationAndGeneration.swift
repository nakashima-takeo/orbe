import OrbeTestSupport
import WebKit
import XCTest

@testable import Orbe

/// `BrowserFindController` の暫定遷移中越境隔離（`committedURL` / `expectedOrigin`）、
/// CSP `sandbox` 不透明オリジン遮断、および `open` / `handleDidFinish` の `findGeneration` 更新を守る。
///
/// 壊れると何が起きるか。暫定遷移中に `webView.url` が先行更新されて別オリジンの DOM へ検索語が自動露出する、
/// CSP `sandbox` ページと通常ページ間で検索語が越境する、あるいは `open`/`handleDidFinish` 切替後に
/// 進行中だった旧検索の遅延応答が件数と確定フラグを上書きする。
extension BrowserFindControllerTests {
  /// 暫定遷移中の `committedURL` / `expectedOrigin` 越境遮断、手動検索での実文書 `window.origin` 確定、
  /// および同一ホスト上 CSP `sandbox` 不透明オリジンの自動再検索遮断を守る。
  func testFindIsolatesProvisionalCrossOriginNavigationAndCSPSandbox() throws {
    let serverA = try LocalLoopbackHTTPServer(responses: [
      "/a": .html("<!doctype html><body><p>needle on origin A</p></body>"),
      "/hang": .hang,
      "/sandbox": .response(
        status: "200 OK", contentType: "text/html; charset=utf-8",
        headers: [("Content-Security-Policy", "sandbox allow-scripts")],
        body: Data("<!doctype html><body><p>needle in sandbox</p></body>".utf8)),
    ])
    let serverB = try LocalLoopbackHTTPServer(responses: [
      "/b": .html("<!doctype html><body><p>needle on origin B</p></body>"),
      "/hang": .hang,
    ])
    defer {
      serverA.stop()
      serverB.stop()
    }

    let registry = BrowserDataStoreRegistry()
    let profileId = UUID()
    let runtimeA = makeRuntime(profileId: profileId, registry: registry)
    let runtimeB = makeRuntime(profileId: profileId, registry: registry)
    let runtimeSandbox = makeRuntime(profileId: profileId, registry: registry)
    defer {
      runtimeA.invalidate()
      runtimeB.invalidate()
      runtimeSandbox.invalidate()
    }
    loadAndWait(runtimeA, url: serverA.url(for: "/a"))
    loadAndWait(runtimeB, url: serverB.url(for: "/b"))
    loadAndWait(runtimeSandbox, url: serverA.url(for: "/sandbox"))
    XCTAssertTrue(
      evalBool(runtimeSandbox.webView, "window.origin === 'null'"),
      "前提: CSP sandbox 文書は不透明オリジン（window.origin === 'null'）")

    let controller = BrowserFindController()
    assertProvisionalAndExpectedOriginGuards(
      controller: controller, runtimeA: runtimeA, runtimeB: runtimeB,
      serverA: serverA, serverB: serverB)
    assertCSPSandboxOpaqueOriginIsolation(
      controller: controller, runtimeA: runtimeA, runtimeSandbox: runtimeSandbox, serverA: serverA)
    assertTrailingDotFQDNOriginConsistencyAndIsolation(
      controller: controller, profileId: profileId, registry: registry, serverA: serverA)
  }

  /// `open(for:committedURL:)` の別対象・`nil` 切替および別文書遷移後の `handleDidFinish` で
  /// `findGeneration` を進めて進行中検索を破棄しつつ、同一文書の手動検索は維持することを守る。
  func testFindOpenAndHandleDidFinishDiscardInFlightSearchByBumpingGeneration() throws {
    let many = String(repeating: "needle ", count: BrowserFindController.maxMatches + 20)
    let serverA = try LocalLoopbackHTTPServer(responses: [
      "/many": .html("<!doctype html><body><p>\(many)</p></body>"),
      "/sandbox": .response(
        status: "200 OK", contentType: "text/html; charset=utf-8",
        headers: [("Content-Security-Policy", "sandbox allow-scripts")],
        body: Data("<!doctype html><body><p>needle in sandbox</p></body>".utf8)),
    ])
    let serverB = try LocalLoopbackHTTPServer(routes: [
      "/b": "<!doctype html><body><p>needle</p></body>"
    ])
    defer {
      serverA.stop()
      serverB.stop()
    }

    let registry = BrowserDataStoreRegistry()
    let profileId = UUID()
    let runtimeA = makeRuntime(profileId: profileId, registry: registry)
    let runtimeB = makeRuntime(profileId: profileId, registry: registry)
    let runtimeSandbox = makeRuntime(profileId: profileId, registry: registry)
    defer {
      runtimeA.invalidate()
      runtimeB.invalidate()
      runtimeSandbox.invalidate()
    }
    loadAndWait(runtimeA, url: serverA.url(for: "/many"))
    loadAndWait(runtimeB, url: serverB.url(for: "/b"))
    loadAndWait(runtimeSandbox, url: serverA.url(for: "/sandbox"))

    let controller = BrowserFindController()

    // 1. open(for: nil, committedURL: nil) への直接切替で進行中検索の遅延応答を破棄する。
    controller.open(for: runtimeA.webView, committedURL: runtimeA.committedURL)
    var staleNilDone = false
    controller.updateQuery("needle") { staleNilDone = true }
    XCTAssertFalse(staleNilDone, "前提: 非同期検索の完了前に open(for: nil) を発行する")
    controller.open(for: nil, committedURL: nil)
    pumpMain(until: { staleNilDone }, timeout: 5, "nil 切替後の旧検索完了を待つ")
    XCTAssertEqual(controller.totalMatches, 0)
    XCTAssertFalse(controller.hasSettledResult)

    // 2. open(for: 別オリジン) への直接切替（close なし・自動再検索なし）でも旧応答を破棄する。
    controller.open(for: runtimeA.webView, committedURL: runtimeA.committedURL)
    var staleCrossDone = false
    controller.updateQuery("needle") { staleCrossDone = true }
    XCTAssertFalse(staleCrossDone, "前提: 非同期検索の完了前に別オリジンへ直接 open する")
    controller.open(for: runtimeB.webView, committedURL: runtimeB.committedURL)
    pumpMain(until: { staleCrossDone }, timeout: 5, "別オリジン切替後の旧検索完了を待つ")
    XCTAssertEqual(controller.totalMatches, 0)
    XCTAssertFalse(controller.hasSettledResult)

    assertHandleDidFinishManualPreservationAndCrossOriginDiscard(
      controller: controller, runtimeA: runtimeA, runtimeB: runtimeB,
      runtimeSandbox: runtimeSandbox)
  }

  // MARK: - 補助

  private func assertProvisionalAndExpectedOriginGuards(
    controller: BrowserFindController,
    runtimeA: BrowserTabRuntime,
    runtimeB: BrowserTabRuntime,
    serverA: LocalLoopbackHTTPServer,
    serverB: LocalLoopbackHTTPServer
  ) {
    // 1. A で検索後、B が A へ暫定遷移開始（webView.url は A、committedURL は B）しても自動検索しない。
    controller.open(for: runtimeA.webView, committedURL: runtimeA.committedURL)
    updateQueryAndWait(controller, "needle")
    XCTAssertEqual(controller.totalMatches, 1)
    controller.close()

    runtimeB.load(serverA.url(for: "/hang"))
    pumpMain(
      until: { runtimeB.webView.url?.port == Int(serverA.port) }, timeout: 5,
      "前提: 暫定遷移で webView.url がオリジン A へ先行切り替わりしている")
    XCTAssertEqual(runtimeB.committedURL?.port, Int(serverB.port))

    controller.open(for: runtimeB.webView, committedURL: runtimeB.committedURL)
    XCTAssertTrue(evalBoolInFindWorld(runtimeB.webView, "return true;"))
    nextTurn()
    XCTAssertFalse(hasHighlights(in: runtimeB.webView), "committedURL 基準により暫定遷移中 B へ自動検索しない")
    XCTAssertEqual(controller.totalMatches, 0)
    XCTAssertFalse(controller.hasSettledResult)

    // 2. スクリプト側 expectedOrigin 照合: UI 側が A と誤認しても実 DOM の window.origin(B) 不一致でスキップ。
    controller.close()
    controller.open(for: runtimeB.webView, committedURL: serverA.url(for: "/a"))
    XCTAssertTrue(evalBoolInFindWorld(runtimeB.webView, "return true;"))
    nextTurn()
    XCTAssertFalse(hasHighlights(in: runtimeB.webView), "スクリプト側 expectedOrigin 不一致で自動検索を遮断する")
    XCTAssertEqual(controller.totalMatches, 0)
    XCTAssertFalse(controller.hasSettledResult)
    runtimeB.webView.stopLoading()
    controller.close()

    // 3. A 表示中に B へ暫定遷移しながら手動検索しても lastSearchOrigin は実文書 A のまま汚染されない。
    controller.open(for: runtimeA.webView, committedURL: runtimeA.committedURL)
    runtimeA.load(serverB.url(for: "/hang"))
    pumpMain(
      until: { runtimeA.webView.url?.port == Int(serverB.port) }, timeout: 5,
      "前提: A 表示中に B への暫定遷移で webView.url が B になる")
    updateQueryAndWait(controller, "needle")
    XCTAssertEqual(controller.totalMatches, 1)

    var bFinished = false
    runtimeA.onDidCommitDocument = { _ in controller.handleDidCommit(for: runtimeA.webView) }
    runtimeA.onNavigationFinish = {
      controller.handleDidFinish(for: runtimeA.webView, committedURL: runtimeA.committedURL)
      bFinished = true
    }
    runtimeA.load(serverB.url(for: "/b"))
    pumpMain(until: { bFinished }, timeout: 5, "B の読込完了")
    XCTAssertTrue(evalBoolInFindWorld(runtimeA.webView, "return true;"))
    nextTurn()
    XCTAssertFalse(hasHighlights(in: runtimeA.webView), "暫定遷移中の手動検索で B への自動再検索が汚染発火しない")
    XCTAssertEqual(controller.totalMatches, 0)
    XCTAssertFalse(controller.hasSettledResult)
    runtimeA.onDidCommitDocument = nil
    runtimeA.onNavigationFinish = nil
    controller.close()
  }

  private func assertCSPSandboxOpaqueOriginIsolation(
    controller: BrowserFindController,
    runtimeA: BrowserTabRuntime,
    runtimeSandbox: BrowserTabRuntime,
    serverA: LocalLoopbackHTTPServer
  ) {
    loadAndWait(runtimeA, url: serverA.url(for: "/a"))
    controller.open(for: runtimeA.webView, committedURL: runtimeA.committedURL)
    updateQueryAndWait(controller, "needle")
    XCTAssertEqual(controller.totalMatches, 1)
    controller.close()

    // 同一ホスト・ポート上の CSP sandbox 文書は window.origin === "null" のため自動検索されない。
    controller.open(for: runtimeSandbox.webView, committedURL: runtimeSandbox.committedURL)
    XCTAssertTrue(evalBoolInFindWorld(runtimeSandbox.webView, "return true;"))
    nextTurn()
    XCTAssertFalse(hasHighlights(in: runtimeSandbox.webView), "CSP sandbox 不透明オリジンへ自動検索しない")
    XCTAssertEqual(controller.totalMatches, 0)
    XCTAssertFalse(controller.hasSettledResult)

    // sandbox 側で手動検索した直後に通常ページ A へ戻っても opaque のため自動検索しない。
    updateQueryAndWait(controller, "needle")
    XCTAssertEqual(controller.totalMatches, 1, "CSP sandbox 上でも手動検索自体は動く")
    controller.close()
    controller.open(for: runtimeA.webView, committedURL: runtimeA.committedURL)
    XCTAssertTrue(evalBoolInFindWorld(runtimeA.webView, "return true;"))
    nextTurn()
    XCTAssertFalse(hasHighlights(in: runtimeA.webView), "不透明オリジンでの検索結果から通常ページへ自動検索しない")
    XCTAssertEqual(controller.totalMatches, 0)
    XCTAssertFalse(controller.hasSettledResult)
    controller.close()
  }

  private func assertHandleDidFinishManualPreservationAndCrossOriginDiscard(
    controller: BrowserFindController,
    runtimeA: BrowserTabRuntime,
    runtimeB: BrowserTabRuntime,
    runtimeSandbox: BrowserTabRuntime
  ) {
    // 1. 同一文書での進行中手動検索（updateQuery・findNext）は、完了前の handleDidFinish で破棄されない。
    controller.open(for: runtimeB.webView, committedURL: runtimeB.committedURL)
    var manualDone = false
    controller.updateQuery("needle") { manualDone = true }
    XCTAssertFalse(manualDone, "前提: 手動検索の完了前に同一文書の handleDidFinish が到着する")
    controller.handleDidFinish(for: runtimeB.webView, committedURL: runtimeB.committedURL)
    pumpMain(until: { manualDone }, timeout: 5, "同一文書 handleDidFinish 後も手動検索が完走する")
    XCTAssertEqual(controller.totalMatches, 1)
    XCTAssertTrue(controller.hasSettledResult)
    XCTAssertTrue(hasHighlights(in: runtimeB.webView))

    controller.handleDidCommit(for: runtimeB.webView)
    var stepDone = false
    controller.findNext { stepDone = true }
    XCTAssertFalse(stepDone, "前提: 手動 step の完了前に同一文書の handleDidFinish が到着する")
    controller.handleDidFinish(for: runtimeB.webView, committedURL: runtimeB.committedURL)
    pumpMain(until: { stepDone }, timeout: 5, "同一文書 handleDidFinish 後も手動 step が完走する")
    XCTAssertEqual(controller.totalMatches, 1)
    XCTAssertTrue(controller.hasSettledResult)
    XCTAssertTrue(hasHighlights(in: runtimeB.webView))

    // 2. CSP sandbox ページで手動検索完了後の同一文書 handleDidFinish でも結果とハイライトを維持する。
    controller.open(for: runtimeSandbox.webView, committedURL: runtimeSandbox.committedURL)
    updateQueryAndWait(controller, "needle")
    XCTAssertEqual(controller.totalMatches, 1)
    XCTAssertTrue(hasHighlights(in: runtimeSandbox.webView))
    controller.handleDidFinish(
      for: runtimeSandbox.webView, committedURL: runtimeSandbox.committedURL)
    XCTAssertTrue(evalBoolInFindWorld(runtimeSandbox.webView, "return true;"))
    XCTAssertEqual(controller.totalMatches, 1, "CSP sandbox の完了済み手動検索を消去しない")
    XCTAssertTrue(controller.hasSettledResult)
    XCTAssertTrue(hasHighlights(in: runtimeSandbox.webView))

    // 3. 自動検索進行中（hasManualSearchInCurrentDocument == false）の別オリジン handleDidFinish は破棄する。
    controller.open(for: runtimeA.webView, committedURL: runtimeA.committedURL)
    updateQueryAndWait(controller, "needle")
    controller.close()
    controller.open(for: runtimeA.webView, committedURL: runtimeA.committedURL)
    controller.handleDidFinish(for: runtimeA.webView, committedURL: runtimeB.committedURL)
    XCTAssertTrue(evalBoolInFindWorld(runtimeA.webView, "return true;"))
    nextTurn()
    XCTAssertEqual(controller.totalMatches, 0, "別オリジン handleDidFinish で自動検索の遅延応答を破棄する")
    XCTAssertFalse(controller.hasSettledResult)
    XCTAssertFalse(hasHighlights(in: runtimeA.webView))
  }

  private func assertTrailingDotFQDNOriginConsistencyAndIsolation(
    controller: BrowserFindController,
    profileId: UUID,
    registry: BrowserDataStoreRegistry,
    serverA: LocalLoopbackHTTPServer
  ) {
    let runtimeDot1 = makeRuntime(profileId: profileId, registry: registry)
    let runtimeDot2 = makeRuntime(profileId: profileId, registry: registry)
    let runtimeNoDot = makeRuntime(profileId: profileId, registry: registry)
    defer {
      runtimeDot1.invalidate()
      runtimeDot2.invalidate()
      runtimeNoDot.invalidate()
    }
    let dotURL = URL(string: "http://localhost.:\(serverA.port)/a")!
    let noDotURL = URL(string: "http://localhost:\(serverA.port)/a")!
    loadAndWait(runtimeDot1, url: dotURL)
    loadAndWait(runtimeDot2, url: dotURL)
    loadAndWait(runtimeNoDot, url: noDotURL)
    XCTAssertEqual(
      evalBool(runtimeDot1.webView, "window.origin === 'http://localhost.:\(serverA.port)'"),
      true, "前提: 末尾ドット付き FQDN は window.origin に末尾ドットを保持する")

    // 末尾ドット付き FQDN での手動検索後、同一オリジン別タブでは自動再検索が成功する。
    controller.open(for: runtimeDot1.webView, committedURL: runtimeDot1.committedURL)
    updateQueryAndWait(controller, "needle")
    XCTAssertEqual(controller.totalMatches, 1)
    controller.close()
    controller.open(for: runtimeDot2.webView, committedURL: runtimeDot2.committedURL)
    pumpMain(
      until: { controller.hasSettledResult && controller.totalMatches == 1 }, timeout: 5,
      "末尾ドット付き FQDN 間の同一オリジン自動再検索が成立する")
    XCTAssertTrue(hasHighlights(in: runtimeDot2.webView))

    // 末尾ドット無しホストは別オリジンであり自動再検索しない。
    controller.close()
    controller.open(for: runtimeNoDot.webView, committedURL: runtimeNoDot.committedURL)
    XCTAssertTrue(evalBoolInFindWorld(runtimeNoDot.webView, "return true;"))
    nextTurn()
    XCTAssertFalse(hasHighlights(in: runtimeNoDot.webView), "末尾ドット有無の別オリジンへ越境しない")
    XCTAssertEqual(controller.totalMatches, 0)
    XCTAssertFalse(controller.hasSettledResult)
  }

  /// DOM Clobbering（`document.body` / `form.hidden` / `childNodes` / `adoptedStyleSheets` 等の上書き）や
  /// SVG 要素を含むページでも検索・ハイライト・クリアが壊れず、文字列キーが隔離ワールドへ露出しないことを守る。
  func testFindResistsDOMClobberingAndUsesSymbolState() throws {
    let clobberHTML = """
      <!doctype html><html><body>
        <img name="adoptedStyleSheets" src="about:blank">
        <form name="body">
          <input name="hidden" value="x">
          <input name="childNodes" value="y">
          <input name="nodeType" value="z">
          <input name="parentNode" value="w">
          <p>clobber-needle-one</p>
        </form>
        <svg viewBox="0 0 100 30"><text x="0" y="20">clobber-needle-two</text></svg>
      </body></html>
      """
    let server = try LocalLoopbackHTTPServer(responses: ["/clobber": .html(clobberHTML)])
    defer { server.stop() }

    let runtime = makeRuntime()
    defer { runtime.invalidate() }
    loadAndWait(runtime, url: server.url(for: "/clobber"))

    let controller = BrowserFindController()
    controller.open(for: runtime.webView, committedURL: runtime.committedURL)
    updateQueryAndWait(controller, "clobber-needle")
    XCTAssertEqual(controller.totalMatches, 2, "DOM Clobbering と SVG 内テキストの双方を検索できる")
    XCTAssertTrue(hasHighlights(in: runtime.webView))
    XCTAssertTrue(
      evalBoolInFindWorld(
        runtime.webView,
        """
        const sheets = Object.getOwnPropertyDescriptor(
          Document.prototype, "adoptedStyleSheets"
        ).get.call(document);
        return sheets.length > 0;
        """),
      "document.adoptedStyleSheets が Clobbering されていても prototype 経由でスタイルシートを装着できる")
    stepAndWait(controller, forward: true)
    XCTAssertEqual(controller.displayCurrentNumber, 2, "DOM Clobbering 下でも次候補ステップ移動が動作する")
    XCTAssertFalse(
      evalBoolInFindWorld(
        runtime.webView,
        "return '__orbeFind' in globalThis || '__orbeFindSheet' in globalThis;"),
      "隔離ワールドの globalThis へ __orbeFind* 文字列プロパティを露出しない")

    controller.close()
    XCTAssertTrue(evalBoolInFindWorld(runtime.webView, "return true;"))
    XCTAssertFalse(hasHighlights(in: runtime.webView), "DOM Clobbering 下でも close() でハイライトを清掃できる")
    XCTAssertTrue(
      evalBoolInFindWorld(
        runtime.webView,
        """
        const sheets = Object.getOwnPropertyDescriptor(
          Document.prototype, "adoptedStyleSheets"
        ).get.call(document);
        return sheets.length === 0;
        """),
      "DOM Clobbering 下でも close() で prototype 経由のスタイルシートを撤去できる")
  }
}
