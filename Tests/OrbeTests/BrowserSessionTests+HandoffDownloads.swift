import Foundation
import OrbeTestSupport
import WebKit
import XCTest

@testable import Orbe

/// 外部転送と `<a download>`・ダウンロード 302 リダイレクトポリシー・未到達タブ即時 2 段階解放の回帰テスト。
extension BrowserSessionTests {
  /// 閲覧中ドメインを外部転送 ON にした直後の `<a download>` が外部転送へ捕捉されダウンロードされないこと、
  /// および `<a download>` 開始後の 302 リダイレクト先が外部転送対象ホスト／非 HTTP スキームのとき
  /// `.cancelled` 遮断（失敗トースト・案内カード・外部起動なし）となることを守る。
  func testAnchorDownloadRespectsExternalHandoffAndDownloadRedirectPolicyCancelsSilently() throws {
    let extServer = try LocalLoopbackHTTPServer(responses: [
      "/secret.bin": .response(
        status: "200 OK", contentType: "application/octet-stream",
        headers: [("Content-Disposition", "attachment; filename=\"secret.bin\"")],
        body: Data("ext-secret".utf8))
    ])
    defer { extServer.stop() }
    let extDownloadURL = URL(string: "http://localhost:\(extServer.port)/secret.bin")!
    let originServer = try makeAnchorDownloadRedirectServer(extDownloadURL: extDownloadURL)
    defer { originServer.stop() }

    let store = BrowserStore.inMemory(language: .ja)
    let fake = BrowserToolsServicesFake()
    let session = BrowserSession(store: store, services: fake)
    defer { session.stop(flushingActiveTab: false) }
    session.start(initialWorkspaceId: UUID(), workspaceName: "orbe")
    session.setBrowserOpen(true)

    var finishes = 0
    session.onActiveNavigationFinish = { finishes += 1 }
    XCTAssertTrue(session.load(originServer.url(for: "/page")))
    pumpMain(until: { finishes >= 1 }, timeout: 5, "元ページ読込完了")
    let runtime = try XCTUnwrap(session.activeRuntime)

    var startedItems: [BrowserDownloadItem] = []
    var failedItems: [BrowserDownloadItem] = []
    var completedItems: [BrowserDownloadItem] = []
    session.downloadManager.onDownloadStarted = { startedItems.append($0) }
    session.downloadManager.onDownloadFailed = { failedItems.append($0) }
    session.downloadManager.onDownloadCompleted = { completedItems.append($0) }

    let policyCtx = DownloadRedirectPolicyContext(
      session: session, runtime: runtime, originServer: originServer,
      extDownloadURL: extDownloadURL,
      fake: fake, startedItems: { startedItems }, failedItems: { failedItems },
      completedItems: { completedItems })
    try assertDownloadRedirectPolicyOutcomes(policyCtx)
    try assertBypassedTabAllowsRedirectDownloadToExternalHost(policyCtx)
    assertAnchorDownloadExternalHandoffCapture(policyCtx)
  }

  private struct DownloadRedirectPolicyContext {
    let session: BrowserSession
    let runtime: BrowserTabRuntime
    let originServer: LocalLoopbackHTTPServer
    let extDownloadURL: URL
    let fake: BrowserToolsServicesFake
    let startedItems: () -> [BrowserDownloadItem]
    let failedItems: () -> [BrowserDownloadItem]
    let completedItems: () -> [BrowserDownloadItem]
  }

  private func makeAnchorDownloadRedirectServer(
    extDownloadURL: URL
  ) throws -> LocalLoopbackHTTPServer {
    let pageHTML = """
      <!doctype html><title>Origin</title><body>
        <a id='same-dl' href='/export.csv' download='export.csv'>same</a>
      </body>
      """
    return try LocalLoopbackHTTPServer(responses: [
      "/page": .html(pageHTML),
      "/export.csv": .response(
        status: "200 OK", contentType: "text/csv; charset=utf-8", body: Data("a,b\n1,2\n".utf8)),
      "/redir-ext": .response(
        status: "302 Found", contentType: "text/plain",
        headers: [
          ("Location", extDownloadURL.absoluteString),
          ("Content-Disposition", "attachment; filename=\"redir-ext.bin\""),
        ],
        body: Data()),
      "/redir-scheme": .redirect("orbe-blocked://launch/file.bin"),
      "/redir-ok": .redirect("/final.txt"),
      "/final.txt": .response(
        status: "200 OK", contentType: "text/plain; charset=utf-8", body: Data("redir-ok".utf8)),
    ])
  }

  private func startDownload(_ runtime: BrowserTabRuntime, url: URL, suggested: String) -> () ->
    Bool
  {
    var started = false
    runtime.webView.startDownload(using: URLRequest(url: url)) { download in
      MainActor.assumeIsolated {
        started = true
        runtime.onDownloadRequested?(download, suggested)
      }
    }
    return { started }
  }

  private func assertDownloadRedirectPolicyOutcomes(_ ctx: DownloadRedirectPolicyContext) throws {
    let (session, runtime, originServer, fake) =
      (ctx.session, ctx.runtime, ctx.originServer, ctx.fake)
    let (failedItems, completedItems) = (ctx.failedItems, ctx.completedItems)
    let startedAllowed = startDownload(
      runtime, url: originServer.url(for: "/redir-ok"), suggested: "redir-ok.bin")
    pumpMain(
      until: { startedAllowed() && completedItems().contains { $0.filename == "final.txt" } },
      timeout: 8, "許可された通常 HTTP リダイレクトダウンロードは完了する")
    let completedAllowed = try XCTUnwrap(completedItems().first { $0.filename == "final.txt" })
    XCTAssertEqual(
      try Data(contentsOf: XCTUnwrap(completedAllowed.destinationURL)), Data("redir-ok".utf8))

    XCTAssertTrue(session.setExternalHandoffHost("localhost", enabled: true))
    let startedCountBeforeExt = ctx.startedItems().count
    let startedExt = startDownload(
      runtime, url: originServer.url(for: "/redir-ext"), suggested: "redir-ext.bin")
    pumpMain(
      until: { startedExt() && session.downloadManager.items.first?.state == .cancelled },
      timeout: 8,
      "外部転送対象ホストへのダウンロード 302 リダイレクトが .cancelled で遮断される")
    XCTAssertTrue(
      holds(for: 0.15) {
        ctx.startedItems().count == startedCountBeforeExt && failedItems().isEmpty
          && session.activeHandoffState == nil && fake.openedExternalURLs.isEmpty
      }, "リダイレクトポリシー遮断時は開始・失敗通知・案内カード・外部起動のいずれも発火しない")

    let itemsBeforeScheme = session.downloadManager.items.count
    let startedScheme = startDownload(
      runtime, url: originServer.url(for: "/redir-scheme"), suggested: "redir-scheme.bin")
    pumpMain(
      until: {
        startedScheme() && session.downloadManager.items.count > itemsBeforeScheme
          && session.downloadManager.items.first?.state == .cancelled
      }, timeout: 8, "非 HTTP スキームへのダウンロード 302 リダイレクトが .cancelled で遮断される")
    XCTAssertEqual(ctx.startedItems().count, startedCountBeforeExt, "非 HTTP 遮断でも開始通知を出さない")
    XCTAssertTrue(failedItems().isEmpty)
  }

  /// 一時バイパス（`openActiveHandoffInApp()`）を登録したタブでは、同じ外部転送対象ホストへの
  /// 302 リダイレクトダウンロードが許可されて保存完了する対を守る。
  private func assertBypassedTabAllowsRedirectDownloadToExternalHost(
    _ ctx: DownloadRedirectPolicyContext
  ) throws {
    let session = ctx.session
    let bypassTab = try XCTUnwrap(session.openTab(url: nil, activate: true))
    XCTAssertTrue(session.load(ctx.extDownloadURL))
    XCTAssertEqual(session.activeHandoffState?.host, "localhost")
    let beforeBypass = ctx.completedItems().count
    XCTAssertTrue(session.openActiveHandoffInApp(), "対象タブに localhost の一時バイパスを登録する")
    pumpMain(
      until: { ctx.completedItems().count == beforeBypass + 1 }, timeout: 8,
      "バイパス直後の直接ダウンロード完了")

    XCTAssertTrue(session.load(ctx.originServer.url(for: "/page")))
    let bypassRuntime = try XCTUnwrap(session.runtimes[bypassTab.id])
    pumpMain(
      until: { bypassRuntime.committedURL == ctx.originServer.url(for: "/page") }, timeout: 6,
      "バイパスタブで元ページへ遷移")
    let beforeRedir = ctx.completedItems().count
    let startedBypassRedir = startDownload(
      bypassRuntime, url: ctx.originServer.url(for: "/redir-ext"), suggested: "redir-ext.bin")
    pumpMain(
      until: { startedBypassRedir() && ctx.completedItems().count == beforeRedir + 1 }, timeout: 8,
      "バイパス登録済みタブでは localhost への 302 リダイレクトダウンロードが許可完了する")
    let saved = try XCTUnwrap(ctx.completedItems().last?.destinationURL)
    XCTAssertEqual(try Data(contentsOf: saved), Data("ext-secret".utf8))
    XCTAssertTrue(session.selectTab(ctx.runtime.tabId))
  }

  private func assertAnchorDownloadExternalHandoffCapture(_ ctx: DownloadRedirectPolicyContext) {
    let (session, runtime, originServer, fake) =
      (ctx.session, ctx.runtime, ctx.originServer, ctx.fake)
    let completedItems = ctx.completedItems
    runtime.webView.evaluateJavaScript("document.getElementById('same-dl').click();")
    pumpMain(
      until: { completedItems().contains { $0.filename == "export.csv" } }, timeout: 8,
      "ポリシー遮断直後の通常 <a download> も正常完了する")

    XCTAssertTrue(session.setExternalHandoffHost("127.0.0.1", enabled: true))
    let extBeforeAnchor = fake.openedExternalURLs.count
    let itemsBeforeAnchor = session.downloadManager.items.count
    runtime.webView.evaluateJavaScript("document.getElementById('same-dl').click();")
    pumpMain(
      until: { session.activeHandoffState?.url == originServer.url(for: "/export.csv") },
      timeout: 5,
      "外部転送 ON のホスト上の <a download> が外部転送案内カードへ捕捉される")
    XCTAssertEqual(
      Array(fake.openedExternalURLs.dropFirst(extBeforeAnchor)),
      [originServer.url(for: "/export.csv")])
    XCTAssertEqual(
      session.downloadManager.items.count, itemsBeforeAnchor,
      "外部転送捕捉時はダウンロード項目を作らない")
  }

  /// 未到達タブの明示外部転送で既存未コミットランタイムが即座に 2 段階解放されること、
  /// および案内カード表示中に裏ランタイムへ遅延 `didCommit` が入っても `hasUnderlyingPage == false` なら
  /// 再外部転送・タブ離脱の双方で確実に切り離し解放されることを守る。
  func testUncommittedHandoffExplicitLoadTwoPhaseReleasesAndDelayedCommitStillDetaches() throws {
    let server = try LocalLoopbackHTTPServer(responses: [
      "/hang": .hang,
      "/home": .html("<!doctype html><title>Home</title><p>ok</p>"),
      "/jump": .redirect("https://www.netflix.com/watch/101"),
    ])
    defer { server.stop() }
    let extURL1 = URL(string: "https://www.netflix.com/watch/101")!
    let extURL2 = URL(string: "https://www.netflix.com/watch/202")!

    let store = BrowserStore.inMemory(language: .ja)
    let fake = BrowserToolsServicesFake()
    let session = BrowserSession(store: store, services: fake)
    defer { session.stop(flushingActiveTab: false) }
    session.start(initialWorkspaceId: UUID(), workspaceName: "orbe")
    session.setBrowserOpen(true)
    XCTAssertTrue(session.setExternalHandoffHost("www.netflix.com", enabled: true))

    // 1. 未到達タブが暫定遷移中に明示外部転送（⌘L）→ UI アンマウント通知後に即座に 2 段階解放される。
    let tab1 = try XCTUnwrap(session.openTab(url: nil, activate: true))
    XCTAssertTrue(session.load(server.url(for: "/hang")))
    let runtime1 = try XCTUnwrap(session.runtimes[tab1.id])
    XCTAssertNil(runtime1.committedPage)

    var callbackSawNilRuntime = false
    var delegateAliveInCallback = false
    session.onActiveDisplayChange = { displayed, _ in
      callbackSawNilRuntime = displayed == nil
      delegateAliveInCallback = runtime1.webView.navigationDelegate != nil
    }
    XCTAssertTrue(session.load(extURL1))
    session.onActiveDisplayChange = nil
    XCTAssertTrue(callbackSawNilRuntime, "未到達ランタイムの即時解放では UI へ nil を渡す")
    XCTAssertTrue(delegateAliveInCallback, "UI 通知中はまだ invalidate されない")
    XCTAssertNil(runtime1.webView.navigationDelegate, "UI 通知直後に invalidate される")
    XCTAssertNil(session.runtimes[tab1.id])
    XCTAssertEqual(session.activeHandoffState?.hasUnderlyingPage, false)

    // 2. 遅延 didCommit 混入後も再外部転送・タブ離脱で確実に切り離され、復帰時は受動案内カードへ戻る。
    try assertDelayedCommitOnUncommittedHandoffDetachesOnReloadAndLeave(
      session: session, server: server, extURL1: extURL1, extURL2: extURL2)
  }

  private func assertDelayedCommitOnUncommittedHandoffDetachesOnReloadAndLeave(
    session: BrowserSession, server: LocalLoopbackHTTPServer, extURL1: URL, extURL2: URL
  ) throws {
    let tab2 = try XCTUnwrap(session.openTab(url: nil, activate: true))
    XCTAssertTrue(session.load(server.url(for: "/jump")))
    pumpMain(until: { session.activeHandoffState?.url == extURL1 }, timeout: 5, "302 捕捉カード表示")
    let runtime2 = try XCTUnwrap(session.runtimes[tab2.id])
    XCTAssertEqual(session.activeHandoffState?.hasUnderlyingPage, false)
    runtime2.committedPage = BrowserTabRuntime.CommittedPage(
      url: server.url(for: "/home"), isLocalHTML: false)
    XCTAssertTrue(session.load(extURL2))
    XCTAssertEqual(session.activeHandoffState?.hasUnderlyingPage, false)
    XCTAssertNil(session.runtimes[tab2.id], "遅延コミット済みでも hasUnderlyingPage == false なら切り離す")
    XCTAssertTrue(runtime2.isInvalidated)

    let tab3 = try XCTUnwrap(session.openTab(url: nil, activate: true))
    XCTAssertTrue(session.load(server.url(for: "/jump")))
    pumpMain(until: { session.activeHandoffState?.url == extURL1 }, timeout: 5, "tab3 302 捕捉")
    let runtime3 = try XCTUnwrap(session.runtimes[tab3.id])
    runtime3.committedPage = BrowserTabRuntime.CommittedPage(
      url: server.url(for: "/home"), isLocalHTML: false)
    _ = try XCTUnwrap(session.openTab(url: nil, activate: true))
    XCTAssertNil(session.runtimes[tab3.id], "タブ離脱時に hasUnderlyingPage == false なら必ず切り離す")
    XCTAssertTrue(runtime3.isInvalidated)
    session.selectTab(tab3.id)
    XCTAssertNil(session.runtimes[tab3.id], "受動案内カード復帰時に裏ランタイムは再生成されない")
    XCTAssertEqual(session.activeHandoffState?.url, extURL1)
    XCTAssertEqual(session.activeHandoffState?.openedExternally, false)
    XCTAssertEqual(session.activeHandoffState?.hasUnderlyingPage, false)
  }
}
