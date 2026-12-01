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
  }

  /// `open(for:committedURL:)` の別対象・`nil` 切替および `handleDidFinish(for:committedURL:)` の
  /// `!canAutoSearch` 経路が `findGeneration` を進め、進行中検索の遅延応答を確実に破棄することを守る。
  func testFindOpenAndHandleDidFinishDiscardInFlightSearchByBumpingGeneration() throws {
    let many = String(repeating: "needle ", count: BrowserFindController.maxMatches + 20)
    let serverA = try LocalLoopbackHTTPServer(routes: [
      "/many": "<!doctype html><body><p>\(many)</p></body>"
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
    defer {
      runtimeA.invalidate()
      runtimeB.invalidate()
    }
    loadAndWait(runtimeA, url: serverA.url(for: "/many"))
    loadAndWait(runtimeB, url: serverB.url(for: "/b"))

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

    // 3. handleDidFinish の !canAutoSearch 経路（手動検索直後は lastSearchOrigin == nil）で旧応答を破棄する。
    var staleFinishDone = false
    controller.updateQuery("needle") { staleFinishDone = true }
    XCTAssertFalse(staleFinishDone, "前提: 非同期手動検索の完了前に handleDidFinish を発行する")
    controller.handleDidFinish(for: runtimeB.webView, committedURL: runtimeB.committedURL)
    pumpMain(until: { staleFinishDone }, timeout: 5, "handleDidFinish 後の旧検索完了を待つ")
    XCTAssertEqual(controller.totalMatches, 0)
    XCTAssertFalse(controller.hasSettledResult)
    XCTAssertFalse(hasHighlights(in: runtimeB.webView))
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
  }
}
