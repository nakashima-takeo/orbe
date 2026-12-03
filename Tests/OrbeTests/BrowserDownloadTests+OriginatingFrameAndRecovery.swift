import Foundation
import OrbeTestSupport
import WebKit
import XCTest

@testable import Orbe

/// 応答ダウンロードの遷移元オリジン検証（`WKDownload.originatingFrame`）、
/// 空 `TODAY` タブ初回ダウンロード復帰の `onActiveDisplayChange` 発火と 2 段階解放後の端末リンク再利用、
/// および未生成 `PINNED` / `Favorites` / URL 付き `TODAY` タブ・案内カード表示中タブの URL/タイトル保全を守る。
extension BrowserDownloadTests {
  /// クロスオリジン iframe からの `window.top.location` 応答ダウンロードを `WKDownload.originatingFrame` で
  /// 即時キャンセル遮断し、同一オリジン iframe からの応答ダウンロードは許可完了する対を守る。
  func testRealWebViewBlocksCrossOriginIframeTopLocationDownloadWhileAllowingSameOrigin() throws {
    let (mainServer, crossServer) = try makeTopLocationDownloadServers()
    defer {
      crossServer.stop()
      mainServer.stop()
    }

    let (session, runtime) = try makeActiveSessionWithRuntime()
    defer { session.stop(flushingActiveTab: false) }
    let spy = BrowserNavigationPolicySpy(target: runtime)
    runtime.webView.navigationDelegate = spy
    defer {
      withExtendedLifetime(spy) {}
      if !runtime.isInvalidated { runtime.webView.navigationDelegate = runtime }
    }
    var completed: [BrowserDownloadItem] = []
    session.downloadManager.onDownloadCompleted = { completed.append($0) }

    let mainURL = mainServer.url(for: "/main")
    loadPageAndWait(runtime, url: mainURL)
    // 1. クロスオリジンおよび不透明 sandbox iframe の window.top.location 応答ダウンロードは即遮断。
    for (frameId, label) in [("cross", "クロスオリジン"), ("sand", "不透明 sandbox")] {
      let before = spy.responseDownloadCount
      runtime.webView.evaluateJavaScript(
        "document.getElementById('\(frameId)').contentWindow.postMessage('go', '*')",
        completionHandler: nil)
      pumpMain(
        until: { spy.responseDownloadCount > before }, timeout: 6,
        "前提: \(label) iframe の top 遷移が navigationResponse:didBecome へ実到達する")
      XCTAssertTrue(
        holds(for: 0.2) { session.downloadManager.items.isEmpty },
        "\(label) iframe 起点の応答ダウンロードは originatingFrame 検証で即キャンセルされ保存されない")
      XCTAssertEqual(runtime.committedURL, mainURL)
    }

    // 2. 対の確かめ: 同一オリジン iframe からの window.top.location 応答ダウンロードは許可され保存完了する。
    runtime.webView.evaluateJavaScript(
      "document.getElementById('same').contentWindow.postMessage('go', '*')",
      completionHandler: nil)
    pumpMain(
      until: { completed.contains { $0.filename == "same-top.bin" } }, timeout: 8,
      "同一オリジン iframe からの top 遷移応答ダウンロードは許可され保存完了する")
    let saved = try XCTUnwrap(completed.first { $0.filename == "same-top.bin" })
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(saved.destinationURL)), Data("same-top-ok".utf8))
  }

  /// 空 `TODAY` タブ初回ダウンロード復帰でアクティブ時のみ `onActiveDisplayChange(nil)` が発火し、
  /// 非アクティブ時は発火せず、`runtimes[tabId] == nil` 解放直後の端末リンクで空タブ再利用が効くことを守る。
  func testEmptyTodayDownloadRecoveryNotifiesOnlyWhenActiveAndReusesTabForTerminalLink() throws {
    let server = try LocalLoopbackHTTPServer(responses: [
      "/dl": .response(
        status: "200 OK", contentType: "application/octet-stream",
        headers: [("Content-Disposition", "attachment; filename=\"empty-rec.bin\"")],
        body: Data("ok".utf8)),
      "/dest": .html("<!doctype html><title>Dest</title><p>reused</p>"),
    ])
    defer { server.stop() }

    let store = BrowserStore.inMemory(language: .ja)
    let session = BrowserSession(store: store)
    session.start(initialWorkspaceId: UUID())
    session.setBrowserOpen(true)
    defer { session.stop(flushingActiveTab: false) }

    // 1. アクティブ空 TODAY タブ復帰: onActiveDisplayChange(nil) が 2 段階解放順序で発火し、直後の端末リンクで同タブを再利用。
    let tabA = try XCTUnwrap(session.openTab(url: nil, activate: true))
    var initialRuntimeA: BrowserTabRuntime?
    var activeDisplayNotifiedNil = false
    var activeDisplayPreservedChrome = false
    var detachedBeforeInvalidate = false
    session.onActiveDisplayChange = { runtime, preservingChrome in
      if runtime == nil {
        activeDisplayNotifiedNil = true
        activeDisplayPreservedChrome = preservingChrome
        detachedBeforeInvalidate =
          session.runtimes[tabA.id] == nil && initialRuntimeA?.isInvalidated == false
      }
    }
    var dlCount = 0
    session.downloadManager.onDownloadCompleted = { _ in dlCount += 1 }
    session.load(server.url(for: "/dl"))
    initialRuntimeA = try XCTUnwrap(session.activeRuntime)
    pumpMain(
      until: {
        dlCount == 1 && session.runtimes[tabA.id] == nil && initialRuntimeA?.isInvalidated == true
      }, timeout: 8, "アクティブ空タブ復帰と 2 段階解放が完了する")
    XCTAssertTrue(activeDisplayNotifiedNil, "アクティブ空タブ復帰で onActiveDisplayChange(nil) が発火する")
    XCTAssertTrue(activeDisplayPreservedChrome, "空タブダウンロード復帰はクローム対話維持フラグを立てる")
    XCTAssertTrue(
      detachedBeforeInvalidate, "onActiveDisplayChange(nil) 通知時は辞書切り離し済みかつ旧ランタイム未破棄")
    XCTAssertEqual(initialRuntimeA?.isInvalidated, true, "通知完了後に旧ランタイムが invalidate される")
    XCTAssertNil(store.tab(id: tabA.id)?.url)

    let countBeforeTerminal = store.tabs.count
    let destURL = server.url(for: "/dest")
    let reused = try XCTUnwrap(session.openTerminalURLWhileOpen(destURL))
    XCTAssertEqual(reused.id, tabA.id, "空タブ復帰直後の端末リンクで新規タブを増やさず同タブを再利用する")
    XCTAssertEqual(store.tabs.count, countBeforeTerminal)
    let reusedRuntime = try XCTUnwrap(session.runtimes[tabA.id])
    pumpMain(
      until: { reusedRuntime.committedURL == destURL && !reusedRuntime.isLoading }, timeout: 6,
      "再利用された空タブで遷移先ページが読み込まれる")

    // 2. 非アクティブ空 TODAY タブ復帰: ランタイム解放と URL クリアは行いつつ onActiveDisplayChange を発火しない。
    try assertInactiveEmptyTodayDownloadRecovery(
      session: session, store: store, dlURL: server.url(for: "/dl"), dlCount: { dlCount })

    // 3. 端末リンク起点（transientEmptyTabIds）2 経路: 開放中の空タブ・閉鎖中の非空タブからのダウンロード復帰。
    try assertTerminalLinkTransientEmptyTabDownloadRecovery(
      session: session, store: store, dlURL: server.url(for: "/dl"), destURL: destURL,
      dlCount: { dlCount })
  }

  private func assertInactiveEmptyTodayDownloadRecovery(
    session: BrowserSession, store: BrowserStore, dlURL: URL, dlCount: () -> Int
  ) throws {
    let tabB = try XCTUnwrap(session.openTab(url: nil, activate: true))
    let countBefore = dlCount()
    session.load(dlURL)
    let runtimeB = try XCTUnwrap(session.runtimes[tabB.id])
    let tabC = try XCTUnwrap(session.openTab(url: nil, activate: true))
    var bgDisplayChangeCount = 0
    session.onActiveDisplayChange = { _, _ in bgDisplayChangeCount += 1 }
    pumpMain(
      until: {
        dlCount() == countBefore + 1 && session.runtimes[tabB.id] == nil && runtimeB.isInvalidated
      }, timeout: 8, "非アクティブ空タブの復帰と 2 段階解放が完了する")
    nextTurn()
    XCTAssertEqual(bgDisplayChangeCount, 0, "非アクティブ空タブ復帰では onActiveDisplayChange を発火しない")
    XCTAssertNil(store.tab(id: tabB.id)?.url)
    XCTAssertEqual(store.activeTab?.id, tabC.id)
  }

  private func assertTerminalLinkTransientEmptyTabDownloadRecovery(
    session: BrowserSession, store: BrowserStore, dlURL: URL, destURL: URL, dlCount: () -> Int
  ) throws {
    // (1) ブラウザ開放中の空 TODAY タブからの openTerminalURLWhileOpen(dlURL) で空タブ復帰・2 段階解放。
    let openEmpty = try XCTUnwrap(session.openTab(url: nil, activate: true))
    let countBeforeOpen = dlCount()
    let openPrepared = try XCTUnwrap(session.openTerminalURLWhileOpen(dlURL))
    XCTAssertEqual(openPrepared.id, openEmpty.id)
    let openRuntime = try XCTUnwrap(session.runtimes[openEmpty.id])
    waitForEmptyTabDownloadRecovery(
      session: session, runtime: openRuntime,
      expectedDownloadCount: countBeforeOpen + 1, dlCount: dlCount,
      "開放中空タブからの端末リンク起点ダウンロード復帰")
    XCTAssertNil(store.tab(id: openEmpty.id)?.url, "開放中の端末リンク起点 DL で DB URL をクリアする")

    // (2) ブラウザ閉鎖中の非空タブからの prepareTerminalURLTab(dlURL) → setBrowserOpen(true) で空タブ復帰。
    let nonEmpty = try XCTUnwrap(session.openTab(url: destURL, activate: true))
    session.setBrowserOpen(false)
    let countBeforeClosed = dlCount()
    let prepared = try XCTUnwrap(session.prepareTerminalURLTab(dlURL))
    XCTAssertNotEqual(prepared.id, nonEmpty.id, "非空タブ上では新規 TODAY タブを作成する")
    XCTAssertNil(session.runtimes[prepared.id], "閉鎖中はランタイムを遅延生成しない")
    session.setBrowserOpen(true)
    let closedRuntime = try XCTUnwrap(session.runtimes[prepared.id])
    waitForEmptyTabDownloadRecovery(
      session: session, runtime: closedRuntime,
      expectedDownloadCount: countBeforeClosed + 1, dlCount: dlCount,
      "閉鎖中非空タブからの端末リンク起点ダウンロード復帰")
    XCTAssertNil(store.tab(id: prepared.id)?.url, "閉鎖中の端末リンク起点 DL で DB URL をクリアする")
  }

  /// 未生成 `PINNED` / `Favorites` / 既存 URL 付き `TODAY` タブおよび案内カード表示中タブでの
  /// 初回ダウンロードで、保存済み URL・タイトルが DB から消去されないことを守る。
  func testUnmaterializedPinnedFavoritesTodayAndHandoffTabsPreserveURLOnInitialDownload() throws {
    let server = try LocalLoopbackHTTPServer(responses: [
      "/dl": .response(
        status: "200 OK", contentType: "application/octet-stream",
        headers: [("Content-Disposition", "attachment; filename=\"keep-url.bin\"")],
        body: Data("payload".utf8))
    ])
    defer { server.stop() }
    let dlURL = server.url(for: "/dl")

    let savedIds: [(UUID, String)]
    do {
      let store = BrowserStore.open(language: .ja)
      XCTAssertTrue(store.available, "前提: 実 SQLite ストアが開かれている")
      let session = BrowserSession(store: store)
      session.start(initialWorkspaceId: UUID())
      defer { session.stop(flushingActiveTab: false) }
      let freeSpace = try XCTUnwrap(store.freeSpaces.first)
      XCTAssertTrue(session.selectSpace(.free(freeSpace.id)))

      // 閉鎖中に未生成タブ 3 種（PINNED / Favorites / URL 付き TODAY）を作成してからブラウザを開く。
      let pinned = try XCTUnwrap(
        session.openTab(section: .pinned, url: dlURL, title: "Saved Pin", activate: false))
      let favorite = try XCTUnwrap(
        session.openTab(section: .favorite, url: dlURL, title: "Saved Fav", activate: false))
      let savedToday = try XCTUnwrap(
        session.openTab(section: .today, url: dlURL, title: "Saved Today", activate: false))
      savedIds = [
        (pinned.id, "Saved Pin"), (favorite.id, "Saved Fav"), (savedToday.id, "Saved Today"),
      ]
      session.setBrowserOpen(true)

      var dlCount = 0
      session.downloadManager.onDownloadCompleted = { _ in dlCount += 1 }
      for (index, (tabId, expectedTitle)) in savedIds.enumerated() {
        XCTAssertTrue(session.selectTab(tabId))
        let rt = try XCTUnwrap(session.runtimes[tabId])
        pumpMain(
          until: { dlCount == index + 1 && !rt.isLoading && !rt.isProvisionalNavigation },
          timeout: 8, "\(expectedTitle) の初回ダウンロード完了")
        XCTAssertEqual(store.tab(id: tabId)?.url, dlURL, "\(expectedTitle) の URL を消去しない")
        XCTAssertEqual(store.tab(id: tabId)?.title, expectedTitle, "\(expectedTitle) のタイトルを消去しない")
        XCTAssertEqual(rt.lastRequestedURL, dlURL)
        XCTAssertEqual(rt.rawURL, dlURL.absoluteString)
        XCTAssertTrue(rt.canReloadOrStop)
        XCTAssertTrue(session.runtimes[tabId] === rt)
      }
    }
    let reopened = BrowserStore.open(language: .ja)
    XCTAssertTrue(reopened.available)
    for (tabId, expectedTitle) in savedIds {
      XCTAssertEqual(reopened.tab(id: tabId)?.url, dlURL, "DB 再読込後も \(expectedTitle) の URL が残る")
      XCTAssertEqual(reopened.tab(id: tabId)?.title, expectedTitle)
    }

    try assertHandoffCardPreventsEmptyTabDownloadClear(dlURL: dlURL)
  }

  // MARK: - 補助

  private func assertHandoffCardPreventsEmptyTabDownloadClear(dlURL: URL) throws {
    let store = BrowserStore.inMemory(language: .ja)
    let fake = BrowserToolsServicesFake()
    let session = BrowserSession(store: store, services: fake)
    session.start(initialWorkspaceId: UUID())
    session.setBrowserOpen(true)
    defer { session.stop(flushingActiveTab: false) }

    XCTAssertTrue(session.setExternalHandoffHost("handoff.example", enabled: true))
    let extURL = URL(string: "https://handoff.example/item")!
    let tab = try XCTUnwrap(session.openTab(url: nil, activate: true))

    session.load(dlURL)
    let runtime = try XCTUnwrap(session.runtimes[tab.id])
    var handoffTriggeredDuringConvert = false
    let originalOnDownloadRequested = runtime.onDownloadRequested
    runtime.onDownloadRequested = { download, name in
      originalOnDownloadRequested?(download, name)
      if !handoffTriggeredDuringConvert {
        handoffTriggeredDuringConvert = true
        // didBecome 到達後に同タブへ明示外部転送カードを立て、未コミットランタイムを即座に 2 段階解放する。
        _ = session.load(extURL)
      }
    }
    pumpMain(
      until: { handoffTriggeredDuringConvert && runtime.isInvalidated }, timeout: 8,
      "ダウンロード切替中の案内カード遷移と未コミットランタイム解放が完了する")
    nextTurn()
    XCTAssertEqual(
      store.tab(id: tab.id)?.url, extURL, "案内カード表示中のダウンロード終了で転送先 URL を消去しない")
    XCTAssertEqual(session.activeHandoffState?.url, extURL)
    XCTAssertNil(session.runtimes[tab.id], "未到達タブへの明示外部転送で未コミットランタイムは解放される")
    XCTAssertTrue(runtime.isInvalidated)
  }

  private func makeTopLocationDownloadServers() throws -> (
    LocalLoopbackHTTPServer, LocalLoopbackHTTPServer
  ) {
    let crossServer = try LocalLoopbackHTTPServer(responses: [
      "/cross-top": .html(
        """
        <!doctype html><body><script>
          window.addEventListener('message', (e) => {
            if (e.data === 'go') window.top.location = location.origin + '/cross-top-dl';
          });
        </script></body>
        """),
      "/cross-top-dl": .response(
        status: "200 OK", contentType: "application/octet-stream",
        headers: [("Content-Disposition", "attachment; filename=\"cross-top.bin\"")],
        body: Data("cross-top-evil".utf8)),
    ])
    let crossOrigin = "http://127.0.0.1:\(crossServer.port)"
    let mainServer = try LocalLoopbackHTTPServer(responses: [
      "/main": .html(
        """
        <!doctype html><body>
          <iframe id='cross' sandbox='allow-scripts allow-top-navigation allow-same-origin'
            src='\(crossOrigin)/cross-top'></iframe>
          <iframe id='sand' sandbox='allow-scripts allow-top-navigation'
            src='/same-top'></iframe>
          <iframe id='same' src='/same-top'></iframe>
        </body>
        """),
      "/same-top": .html(
        """
        <!doctype html><body><script>
          window.addEventListener('message', (e) => {
            if (e.data === 'go') window.top.location = '/same-top-dl';
          });
        </script></body>
        """),
      "/same-top-dl": .response(
        status: "200 OK", contentType: "application/octet-stream",
        headers: [("Content-Disposition", "attachment; filename=\"same-top.bin\"")],
        body: Data("same-top-ok".utf8)),
    ])
    return (mainServer, crossServer)
  }

  /// `clearTabNavigation` の DB 失敗時に 2 段階解放・二重ダウンロードを起こさず安全フォールバックし、
  /// `PINNED` 昇格・外部転送カード切替でも空タブ復帰フラグが確実に落ちることを守る。
  func testEmptyTabDownloadDBFailurePreventsDoubleDownloadAndPromotionClearsFlag() throws {
    let server = try LocalLoopbackHTTPServer(responses: [
      "/dl": .response(
        status: "200 OK", contentType: "application/octet-stream",
        headers: [("Content-Disposition", "attachment; filename=\"db-fail.bin\"")],
        body: Data("ok".utf8)),
      "/hang": .hang,
    ])
    defer { server.stop() }
    let dlURL = server.url(for: "/dl")

    let originalOverride = BrowserPersistence.folderOverride
    defer { BrowserPersistence.folderOverride = originalOverride }
    let folder = TestScratch.caseDir.appendingPathComponent(
      "dl-clear-fail/browser", isDirectory: true)
    BrowserPersistence.folderOverride = folder
    let wsId = UUID()
    do {
      let seeded = BrowserStore.open(language: .ja)
      _ = seeded.setCurrentWorkspace(wsId, name: "ws", now: Date())
    }
    let rawDB = try SQLiteDatabase(url: folder.appendingPathComponent("db.sqlite"))
    try rawDB.exec(
      """
      CREATE TRIGGER block_clear_nav BEFORE UPDATE OF url ON tabs
      WHEN NEW.url IS NULL
      BEGIN SELECT RAISE(ABORT, 'blocked-clear-nav'); END;
      """)
    let loaded = try BrowserDatabase.loadOrSeed(rawDB, language: .ja, now: Date())
    let store = BrowserStore(
      opening: .opened(
        BrowserDatabase.Opened(
          database: BrowserDatabase(rawDB), memory: loaded.memory,
          seededFreeSpaces: loaded.seededFreeSpaces)))
    let session = BrowserSession(store: store)
    session.start(initialWorkspaceId: wsId, workspaceName: "ws")
    session.setBrowserOpen(true)
    defer { session.stop(flushingActiveTab: false) }

    var dlCount = 0
    session.downloadManager.onDownloadCompleted = { _ in dlCount += 1 }
    let tab = try XCTUnwrap(session.openTab(url: nil, activate: true))
    session.load(dlURL)
    let runtime = try XCTUnwrap(session.runtimes[tab.id])
    pumpMain(until: { dlCount == 1 && !runtime.isLoading }, timeout: 8, "初回ダウンロード完了")
    XCTAssertTrue(holds(for: 0.2) { dlCount == 1 }, "DB 失敗時に再読込による二重ダウンロードを起こさない")
    XCTAssertTrue(session.runtimes[tab.id] === runtime && !runtime.isInvalidated)
    XCTAssertFalse(runtime.startedFromEmptyTab, "保全ルート進入後は startedFromEmptyTab を落とす")

    try assertPromotionAndHandoffClearEmptyTabFlag(
      session: session, hangURL: server.url(for: "/hang"))
  }

  private func assertPromotionAndHandoffClearEmptyTabFlag(
    session: BrowserSession, hangURL: URL
  ) throws {
    let pinTab = try XCTUnwrap(session.openTab(url: nil, activate: true))
    session.load(hangURL)
    let pinRuntime = try XCTUnwrap(session.runtimes[pinTab.id])
    session.transientEmptyTabIds.insert(pinTab.id)
    XCTAssertTrue(pinRuntime.startedFromEmptyTab)
    XCTAssertTrue(session.moveTab(pinTab.id, to: .pinned))
    XCTAssertFalse(pinRuntime.startedFromEmptyTab)
    XCTAssertFalse(session.transientEmptyTabIds.contains(pinTab.id))

    XCTAssertTrue(session.setExternalHandoffHost("external.example", enabled: true))
    let handoffTab = try XCTUnwrap(session.openTab(url: nil, activate: true))
    session.load(hangURL)
    let handoffRuntime = try XCTUnwrap(session.runtimes[handoffTab.id])
    session.transientEmptyTabIds.insert(handoffTab.id)
    XCTAssertTrue(handoffRuntime.startedFromEmptyTab)
    XCTAssertTrue(session.load(URL(string: "https://external.example/app")!))
    XCTAssertFalse(handoffRuntime.startedFromEmptyTab)
    XCTAssertFalse(session.transientEmptyTabIds.contains(handoffTab.id))
  }
}
