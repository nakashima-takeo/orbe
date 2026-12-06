import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// Worktree localhost `LIVE` 自動検知 UI の視覚確認カット（Dark / Light 両外観）。
/// 1) ローカルスペース最上部 `LIVE` カード（稼働 2 件［5 桁ポート・長 worktree 名含む］＋停止 1 件・LIVE 選択中・下端 `● 2`）
/// 2) 自由スペース表示中の下端ローカルスペースボタン `● 2`（長い workspace 名の末尾省略・ピル非欠落）
/// 3) 右シート非焦点自動オープン状態（左層に焦点を残したまま右シートに `LIVE` ページ表示）
extension DesignFlowSnapshotTests {
  func captureBrowserLiveShots(
    window: NSWindow, stage: NSView, faces: GroupFacesView, browser: BrowserLayerView,
    idx: inout Int
  ) throws {
    let session = browser.session
    let workspaceId = try XCTUnwrap(session.store.currentWorkspaceId)
    let originalName = session.store.currentWorkspaceName
    let personalSpace = try XCTUnwrap(session.store.freeSpaces.first { $0.icon == .person })
    let activeEntry = try populateLiveFixtureEntries(in: session, workspaceId: workspaceId)

    defer {
      session.updateLiveWorkspaceTargets([])
      session.syncCurrentWorkspace(workspaceId, name: originalName)
      browser.setSheetRatio(BrowserResizeSession.defaultRatio)
      window.appearance = NSAppearance(named: .darkAqua)
    }

    // 実ループバック接続を避けるため、閉鎖中に LIVE を選択してローカル HTML を流し込んでから開く。
    browser.setMode(.closed, animated: false)
    XCTAssertNotNil(session.selectLiveEntry(activeEntry.id))
    let target = try XCTUnwrap(session.activeTarget)
    _ = try XCTUnwrap(session.ensureRuntime(for: target))
    browser.setMode(.full, animated: false)
    browser.setSidebarOpen(true)
    browser.setFocused(true)
    loadLiveFixturePage(in: browser, url: activeEntry.url)

    for (appearance, suffix) in [(NSAppearance.Name.darkAqua, "dark"), (.aqua, "light")] {
      window.appearance = NSAppearance(named: appearance)
      try writeBrowserShot(
        stage: stage, browser: browser, captureWeb: true, idx: &idx,
        label: "live_local_sidebar_\(suffix)")
    }

    session.syncCurrentWorkspace(workspaceId, name: "orbe-enterprise-monorepo")
    _ = session.selectSpace(.free(personalSpace.id))
    loadBrowserFixturePage(in: browser)
    for (appearance, suffix) in [(NSAppearance.Name.darkAqua, "dark"), (.aqua, "light")] {
      window.appearance = NSAppearance(named: appearance)
      try writeBrowserShot(
        stage: stage, browser: browser, captureWeb: true, idx: &idx,
        label: "live_free_switcher_\(suffix)")
    }

    session.syncCurrentWorkspace(workspaceId, name: originalName)
    faces.show(.editor, animated: false)
    XCTAssertNotNil(session.selectLiveEntry(activeEntry.id))
    browser.setMode(.sheet, animated: false)
    browser.setSheetRatio(BrowserResizeSession.defaultRatio)
    browser.setSidebarOpen(false)
    browser.setFocused(false)
    loadLiveFixturePage(in: browser, url: activeEntry.url)
    for (appearance, suffix) in [(NSAppearance.Name.darkAqua, "dark"), (.aqua, "light")] {
      window.appearance = NSAppearance(named: appearance)
      try writeBrowserShot(
        stage: stage, browser: browser, captureWeb: true, idx: &idx,
        label: "live_sheet_auto_open_\(suffix)")
    }
  }

  private func populateLiveFixtureEntries(in session: BrowserSession, workspaceId: UUID) throws
    -> BrowserLiveEntry
  {
    let rootPrimary = "/Users/dev/orbe"
    let rootLong = "/Users/dev/feature-checkout-payment-retry-flow"
    let rootStopped = "/Users/dev/orbe-api-gateway"
    session.updateLiveWorkspaceTargets([
      BrowserLiveWorkspaceTarget(
        workspaceId: workspaceId, roots: [rootPrimary, rootLong, rootStopped])
    ])
    let stoppedServer = try makeLiveFixtureServer(root: rootStopped, port: 3000, pid: 201)
    let runningPrimary = try makeLiveFixtureServer(root: rootPrimary, port: 5174, pid: 202)
    let runningFiveDigit = try makeLiveFixtureServer(root: rootLong, port: 12345, pid: 203)
    session.applyLiveObservedSnapshot(
      BrowserLiveObservedSnapshot(running: [stoppedServer, runningPrimary, runningFiveDigit]))
    session.applyLiveObservedSnapshot(
      BrowserLiveObservedSnapshot(running: [runningPrimary, runningFiveDigit]))
    XCTAssertEqual(session.liveStore.runningCount(for: workspaceId), 2)
    XCTAssertEqual(session.liveStore.entries(for: workspaceId).count, 3)
    return try XCTUnwrap(session.liveStore.entries(for: workspaceId).first { $0.port == 5174 })
  }

  private func makeLiveFixtureServer(root: String, port: UInt16, pid: pid_t) throws
    -> BrowserLiveObservedServer
  {
    let url = try XCTUnwrap(BrowserLivePortFilter.serverURL(displayHost: "localhost", port: port))
    return BrowserLiveObservedServer(
      key: BrowserLiveObservedKey(worktreeRoot: root, baseHost: "localhost", port: port),
      displayHost: "localhost",
      identity: BrowserLiveProcessIdentity(pid: pid, startSec: 1, startUsec: 0),
      url: url,
      isBaseline: true)
  }

  private func loadLiveFixturePage(in browser: BrowserLayerView, url: URL) {
    var finished = false
    browser.onNavigationFinish = { finished = true }
    browser.loadHTMLString(Self.browserLiveFixtureHTML, baseURL: url)
    pumpMain(until: { finished }, timeout: 5, "LIVE ローカル HTML の読み込み完了")
    RunLoop.main.run(until: Date().addingTimeInterval(0.15))
  }

  private static let browserLiveFixtureHTML = """
    <!doctype html>
    <html lang="ja"><head><meta charset="utf-8"><style>
    :root { color-scheme: dark light; --bg: #13111a; --card: #1d1929; --line: rgba(199,185,235,.12);
      --t1: #e6e1f0; --t2: #b8afc4; --t3: #8b8397; --live: #82d894; --teal: #7fd0c3; }
    @media (prefers-color-scheme: light) {
      :root { --bg: #faf9fd; --card: #ffffff; --line: rgba(110,90,170,.16);
        --t1: #3a3151; --t2: #5f5678; --t3: #8d85a3; --live: #279a4d; --teal: #178a76; }
    }
    * { box-sizing: border-box; }
    body { margin: 0; padding: 24px 26px; background: var(--bg); color: var(--t1);
      font: 13px/1.6 -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif; }
    .pill { display: inline-flex; align-items: center; gap: 6px; padding: 2px 10px;
      border-radius: 99px; font: 11px ui-monospace, Menlo, monospace;
      background: rgba(127,208,195,.14); color: var(--teal); }
    .dot { width: 6px; height: 6px; border-radius: 50%; background: var(--live);
      box-shadow: 0 0 6px var(--live); }
    h1 { margin: 12px 0 6px; font-size: 20px; font-weight: 600; }
    p { margin: 0 0 18px; color: var(--t2); }
    .grid { display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); gap: 12px; }
    .card { padding: 14px 16px; border-radius: 10px; background: var(--card);
      border: 1px solid var(--line); }
    .k { font: 10.5px ui-monospace, Menlo, monospace; color: var(--t3); margin-bottom: 4px; }
    .v { font: 600 15px ui-monospace, Menlo, monospace; color: var(--t1); }
    </style></head><body>
    <span class="pill"><i class="dot"></i>LIVE · AUTO-DETECTED</span>
    <h1>localhost:5174 — orbe</h1>
    <p>worktree 配下で自動検知されたローカル開発サーバーのプレビュー。</p>
    <div class="grid">
      <div class="card"><div class="k">WORKTREE</div><div class="v">orbe</div></div>
      <div class="card"><div class="k">STATUS</div><div class="v">200 text/html</div></div>
      <div class="card"><div class="k">STORAGE</div><div class="v">volatile (non-DB)</div></div>
      <div class="card"><div class="k">FOCUS</div><div class="v">non-stealing</div></div>
    </div>
    </body></html>
    """
}
