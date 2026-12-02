import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 内蔵ブラウザのページ操作ツール群（URL 全幅編集・`⋯` メニュー・`⌘F` ハイライト・
/// Console / Network ドロワー・ダウンロード・ビュー内 JS ダイアログ）の視覚確認カット。
extension DesignFlowSnapshotTests {
  func captureBrowserTools(
    window: NSWindow, stage: NSView, browser: BrowserLayerView, idx: inout Int
  ) throws {
    _ = browser.session.selectSpace(.local)
    browser.setMode(.sheet, animated: false)
    browser.setSidebarOpen(false)
    browser.setFocused(true)
    loadBrowserToolsFixturePage(in: browser)

    try captureURLEditingExpansion(window: window, stage: stage, browser: browser, idx: &idx)
    try captureMoreMenuShots(window: window, stage: stage, browser: browser, idx: &idx)
    try captureFindBarHighlightShots(window: window, stage: stage, browser: browser, idx: &idx)
    try captureConsoleDrawerShots(window: window, stage: stage, browser: browser, idx: &idx)
    try captureDownloadsShot(window: window, stage: stage, browser: browser, idx: &idx)
    try captureJSDialogShots(window: window, stage: stage, browser: browser, idx: &idx)
    try captureHandoffCardShots(window: window, stage: stage, browser: browser, idx: &idx)
  }

  /// 1. URL 欄編集中・全幅展開（右シート狭幅 Dark）。
  private func captureURLEditingExpansion(
    window: NSWindow, stage: NSView, browser: BrowserLayerView, idx: inout Int
  ) throws {
    window.appearance = NSAppearance(named: .darkAqua)
    browser.setMode(.sheet, animated: false)
    browser.setSheetRatio(360.0 / 1100.0)
    browser.setFocused(true)
    stage.layoutSubtreeIfNeeded()
    browser.beginURLEditing()
    stage.layoutSubtreeIfNeeded()
    try writeBrowserShot(
      stage: stage, browser: browser, captureWeb: true, idx: &idx,
      label: "url_editing_fullwidth_dark")
    browser.cancelURLEditing()
    browser.setSheetRatio(BrowserResizeSession.defaultRatio)
  }

  /// 2. `⋯` 4 ブロックメニュー（Dark / Light、倍率 110%・サイト見出し・4 ブロック全項目）。
  private func captureMoreMenuShots(
    window: NSWindow, stage: NSView, browser: BrowserLayerView, idx: inout Int
  ) throws {
    browser.setMode(.full, animated: false)
    browser.setSidebarOpen(false)
    browser.setFocused(true)
    browser.zoomIn()
    XCTAssertEqual(browser.session.activeZoomPercent, 110)
    browser.openPopover(.moreMenu)
    for (appearance, suffix) in [(NSAppearance.Name.darkAqua, "dark"), (.aqua, "light")] {
      window.appearance = NSAppearance(named: appearance)
      try writeBrowserShot(
        stage: stage, browser: browser, captureWeb: true, idx: &idx,
        label: "more_menu_\(suffix)")
    }
    try captureMoreMenuAlwaysExternalOnShots(
      window: window, stage: stage, browser: browser, idx: &idx)
    browser.closePopover()
    browser.resetZoom()
    window.appearance = NSAppearance(named: .darkAqua)
  }

  /// 3. インライン `⌘F` 検索バー＋ページ内 CSS ハイライト（Dark / Light、`2 / 5` 件数・黄＋橙実写）。
  private func captureFindBarHighlightShots(
    window: NSWindow, stage: NSView, browser: BrowserLayerView, idx: inout Int
  ) throws {
    browser.setMode(.full, animated: false)
    browser.setSidebarOpen(false)
    browser.setFocused(true)
    browser.openFindBar()
    browser.findController.updateQuery("Sync")
    pumpMain(until: { browser.findController.totalMatches == 5 }, timeout: 5, "⌘F 初回検索完了")
    var stepDone = false
    browser.findController.findNext { stepDone = true }
    pumpMain(until: { stepDone }, timeout: 5, "⌘F 2 件目移動完了")
    XCTAssertEqual(browser.findController.totalMatches, 5)
    XCTAssertEqual(browser.findController.displayCurrentNumber, 2)

    for (appearance, suffix) in [(NSAppearance.Name.darkAqua, "dark"), (.aqua, "light")] {
      window.appearance = NSAppearance(named: appearance)
      try writeBrowserShot(
        stage: stage, browser: browser, captureWeb: true, idx: &idx,
        label: "find_highlight_\(suffix)")
    }
    browser.closeFindBar(focusingBrowser: false)
    window.appearance = NSAppearance(named: .darkAqua)
  }

  /// 4. Console 広幅右側 368pt（Dark / Light）と 5. Console 狭幅下部配置＋Network タブ（Dark）。
  private func captureConsoleDrawerShots(
    window: NSWindow, stage: NSView, browser: BrowserLayerView, idx: inout Int
  ) throws {
    populateConsoleAndNetworkFixtures(in: browser)

    browser.setMode(.full, animated: false)
    browser.setSidebarOpen(false)
    browser.setFocused(true)
    browser.consoleModel.activeTab = .console
    browser.setConsoleOpen(true, focusingBrowser: false)
    stage.layoutSubtreeIfNeeded()
    XCTAssertEqual(browser.consoleModel.placement, .right)
    XCTAssertGreaterThan(browser.toolbar.consoleErrorCount, 0)

    for (appearance, suffix) in [(NSAppearance.Name.darkAqua, "dark"), (.aqua, "light")] {
      window.appearance = NSAppearance(named: appearance)
      try writeBrowserShot(
        stage: stage, browser: browser, captureWeb: true, idx: &idx,
        label: "console_wide_\(suffix)")
    }

    // 狭幅右シート（< 680pt）で下部配置＋Network タブを確認。
    window.appearance = NSAppearance(named: .darkAqua)
    browser.setMode(.sheet, animated: false)
    browser.setSheetRatio(BrowserResizeSession.defaultRatio)
    browser.consoleModel.activeTab = .network
    stage.layoutSubtreeIfNeeded()
    XCTAssertEqual(browser.consoleModel.placement, .bottom)
    try writeBrowserShot(
      stage: stage, browser: browser, captureWeb: true, idx: &idx,
      label: "console_narrow_network_dark")

    browser.consoleModel.activeTab = .console
    browser.setConsoleOpen(false, focusingBrowser: false)
    browser.mountedRuntime?.consoleLog.clear()
    browser.syncConsoleState()
  }

  /// 6. ダウンロード一覧ポップオーバー＋サイドバー下部進行中カード（Dark・実 `WKDownload` 駆動）。
  private func captureDownloadsShot(
    window: NSWindow, stage: NSView, browser: BrowserLayerView, idx: inout Int
  ) throws {
    window.appearance = NSAppearance(named: .darkAqua)
    let profileId = try XCTUnwrap(browser.session.activeProfileId)
    let runtime = try XCTUnwrap(browser.mountedRuntime)
    let manager = browser.session.downloadManager

    let server = try LocalLoopbackHTTPServer(responses: [
      "/trace": .response(
        status: "200 OK", contentType: "application/json",
        headers: [("Content-Disposition", "attachment; filename=\"webkit-trace-2026.json\"")],
        body: Data(repeating: 0x20, count: 64 * 1024)),
      "/bundle": .partialBinary(
        contentType: "application/octet-stream",
        headers: [("Content-Disposition", "attachment; filename=\"orbe-browser-bundle-v12.dmg\"")],
        head: Data(repeating: 0x41, count: 64 * 1024),
        totalLength: 100 * 1024),
    ])
    defer {
      browser.closePopover()
      manager.cancelAndPurge(profileId: profileId)
      browser.toastModel.clear()
      browser.setSidebarOpen(false)
      server.stop()
    }

    runtime.webView.startDownload(using: URLRequest(url: server.url(for: "/trace"))) { download in
      MainActor.assumeIsolated { runtime.onDownloadRequested?(download, "webkit-trace-2026.json") }
    }
    pumpMain(
      until: {
        manager.items(for: profileId).contains {
          $0.filename == "webkit-trace-2026.json" && $0.state == .completed
        }
      }, timeout: 8, "視覚確認用の完了ダウンロード完了")

    runtime.webView.startDownload(using: URLRequest(url: server.url(for: "/bundle"))) { download in
      MainActor.assumeIsolated {
        runtime.onDownloadRequested?(download, "orbe-browser-bundle-v12.dmg")
      }
    }
    pumpMain(
      until: {
        manager.activeDownloads(for: profileId).contains {
          $0.filename == "orbe-browser-bundle-v12.dmg" && $0.receivedBytes > 0
            && $0.expectedBytes > 0
        }
      }, timeout: 8, "視覚確認用の進行中ダウンロード進捗反映")

    browser.toastModel.clear()
    browser.setMode(.full, animated: false)
    browser.setSidebarOpen(true)
    browser.setFocused(true)
    browser.openPopover(.downloads)
    try writeBrowserShot(
      stage: stage, browser: browser, captureWeb: true, idx: &idx,
      label: "downloads_popover_and_card_dark")
  }

  /// 7. ビュー内 JS ダイアログカード（prompt + 2 件目抑止チェック付き confirm、Dark）。
  /// 同期 JS ダイアログ待機中は WebContent が `takeSnapshot` へ応答できないため、
  /// ダイアログ起動直前に背景ページの静止画を合成しておいてから撮影する。
  private func captureJSDialogShots(
    window: NSWindow, stage: NSView, browser: BrowserLayerView, idx: inout Int
  ) throws {
    window.appearance = NSAppearance(named: .darkAqua)
    browser.setMode(.full, animated: false)
    browser.setSidebarOpen(false)
    browser.setFocused(true)
    browser.focusBrowser()
    stage.layoutSubtreeIfNeeded()
    let webView = try XCTUnwrap(browser.webView)

    let snapshot = BrowserWebSnapshotOverlay(browser: browser)
    var snapshotReady = false
    var snapshotCaptured = false
    snapshot.capture { ok in
      snapshotCaptured = ok
      snapshotReady = true
    }
    pumpMain(until: { snapshotReady }, timeout: 5, "JS ダイアログ背景スナップショット取得")
    XCTAssertTrue(snapshotCaptured, "JS ダイアログ背景スナップショット取得に失敗した")
    defer { snapshot.clear() }

    var scriptFinished = false
    webView.evaluateJavaScript(
      """
      (() => {
        prompt('テスト用の環境名を入力してください', 'staging-tokyo');
        confirm('このページのローカル変更を破棄して続行しますか？');
        return true;
      })()
      """
    ) { _, _ in
      scriptFinished = true
    }

    pumpMain(until: { browser.dialogModel.presentation != nil }, timeout: 5, "prompt ダイアログ提示")
    try writeBrowserShot(
      stage: stage, browser: browser, captureWeb: false, idx: &idx,
      label: "js_dialog_prompt_dark")
    browser.dialogModel.confirmCurrent()

    pumpMain(
      until: { browser.dialogModel.presentation?.showsSuppressOption == true },
      timeout: 5, "2 件目 confirm ダイアログ提示")
    try writeBrowserShot(
      stage: stage, browser: browser, captureWeb: false, idx: &idx,
      label: "js_dialog_confirm_suppress_dark")
    browser.dialogModel.cancelCurrent()

    pumpMain(until: { scriptFinished }, timeout: 5, "JS ダイアログ完了")
  }

  private func populateConsoleAndNetworkFixtures(in browser: BrowserLayerView) {
    guard let runtime = browser.mountedRuntime else { return }
    let log = runtime.consoleLog
    log.clear()
    log.appendConsoleEntry(
      level: .info, message: "SyncClient connected (wss://api.orbe.dev/v2/stream)",
      source: "sync.ts:42")
    log.appendConsoleEntry(
      level: .warn, message: "Deprecated header X-Orbe-Legacy detected on /v2/state",
      source: "http.ts:118")
    log.appendConsoleEntry(
      level: .error, message: "TypeError: Cannot read properties of undefined (reading 'cursor')",
      source: "editor-bridge.ts:89")
    log.appendNetworkEntry(
      BrowserNetworkEntry(
        id: UUID(), transport: "fetch", method: "GET", url: "/api/v2/workspaces",
        status: 200, statusText: "OK", durationMs: 38, aborted: false, timestamp: Date()))
    log.appendNetworkEntry(
      BrowserNetworkEntry(
        id: UUID(), transport: "fetch", method: "GET", url: "/api/v2/preview/draft",
        status: 404, statusText: "Not Found", durationMs: 64, aborted: false, timestamp: Date()))
    log.appendNetworkEntry(
      BrowserNetworkEntry(
        id: UUID(), transport: "fetch", method: "GET", url: "/api/v2/search?q=sy",
        status: 0, statusText: "aborted", durationMs: 12, aborted: true, timestamp: Date()))
    log.appendNetworkEntry(
      BrowserNetworkEntry(
        id: UUID(), transport: "fetch", method: "POST", url: "/api/v2/sync/commit",
        status: 503, statusText: "Service Unavailable", durationMs: 412, aborted: false,
        timestamp: Date()))
    var evalDone = false
    log.evaluateJavaScript("document.querySelector('h1')", in: runtime.webView) {
      evalDone = true
    }
    pumpMain(until: { evalDone }, timeout: 5, "Console JS 評価完了")
    browser.syncConsoleState()
  }

  private func loadBrowserToolsFixturePage(in browser: BrowserLayerView) {
    var finished = false
    browser.onNavigationFinish = { finished = true }
    browser.loadHTMLString(
      Self.browserToolsFixtureHTML,
      baseURL: URL(string: "https://docs.orbe.dev/browser/sync-guide"))
    pumpMain(until: { finished }, timeout: 5, "ツール確認用 HTML の読み込み完了")
    if let tab = browser.session.store.activeTab {
      _ = browser.session.store.updateTabTitle(tab.id, title: "SyncClient Architecture — Orbe")
    }
    RunLoop.main.run(until: Date().addingTimeInterval(0.15))
  }

  /// `"Sync"` がちょうど 5 箇所（うち 1 箇所は `<span>` インライン跨ぎ）出現するローカル HTML。
  private static let browserToolsFixtureHTML = """
    <!doctype html>
    <html lang="ja"><head><meta charset="utf-8"><style>
    :root { color-scheme: dark light; --bg: #13111a; --card: #1d1929; --line: rgba(199,185,235,.12);
      --t1: #e6e1f0; --t2: #b8afc4; --t3: #8b8397; --ac: #9068f0; --ok: #82d894; }
    @media (prefers-color-scheme: light) {
      :root { --bg: #faf9fd; --card: #ffffff; --line: rgba(110,90,170,.16);
        --t1: #3a3151; --t2: #5f5678; --t3: #8d85a3; --ac: #6d43d8; --ok: #279a4d; }
    }
    * { box-sizing: border-box; }
    body { margin: 0; padding: 24px 28px; background: var(--bg); color: var(--t1);
      font: 13px/1.65 -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif; }
    .badge { display: inline-flex; align-items: center; gap: 6px; padding: 2px 9px;
      border-radius: 99px; font: 11px ui-monospace, Menlo, monospace;
      background: rgba(144,104,240,.16); color: var(--ac); }
    .dot { width: 7px; height: 7px; border-radius: 50%; background: var(--ok); }
    h1 { margin: 12px 0 6px; font-size: 20px; font-weight: 600; }
    p { margin: 0 0 16px; color: var(--t2); }
    .grid { display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 12px; }
    .card { padding: 14px 16px; border-radius: 10px; background: var(--card);
      border: 1px solid var(--line); }
    .k { font: 10.5px ui-monospace, Menlo, monospace; color: var(--t3); margin-bottom: 4px; }
    .v { font: 600 15px ui-monospace, Menlo, monospace; color: var(--t1); }
    .code { font: 12px ui-monospace, Menlo, monospace; color: var(--ac); }
    </style></head><body>
    <span class="badge"><i class="dot"></i>LIVE · docs.orbe.dev</span>
    <h1>Orbe Preview — SyncClient</h1>
    <p>インライン要素を跨ぐ <span class="code"><span>Sy</span><span>nc</span></span> 語句も
      CSS Custom Highlight API で強調し、SyncEngine の状態を確認できます。</p>
    <div class="grid">
      <div class="card"><div class="k">PROTOCOL</div><div class="v">Sync / WebSocket v2</div></div>
      <div class="card"><div class="k">CHECKPOINT</div><div class="v">Auto Sync Enabled</div></div>
    </div>
    </body></html>
    """
}
