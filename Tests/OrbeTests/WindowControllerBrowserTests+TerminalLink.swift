import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 端末リンククリック（`WindowController.openTerminalWebURL`）の内蔵ブラウザ連動・
/// 端末寸法不変・閉鎖状態からの事前タブ準備（旧タブ誤 materialize 防止）・開放中オーバーレイ片付け・
/// `forceExternal`／登録済みドメイン直接外部送出を E2E で守る。
extension WindowControllerBrowserTests {
  /// ブラウザ閉鎖中の端末クリックは、前回アクティブタブを materialize せずに新規タブを用意してから
  /// 右シートを開き、端末ビューの寸法を 1px も変えない。`forceExternal` と登録済みドメインは右シートを開かず外部送出する。
  @MainActor
  func testTerminalLinkClosedBrowserPreparesTabWithoutMaterializingPreviousOrResizingTerminal()
    throws
  {
    let server = try LocalLoopbackHTTPServer(routes: [
      "/from-term": "<!doctype html><title>FromTerm</title><p>ok</p>",
      "/existing": "<!doctype html><title>Existing</title><p>old</p>",
    ])
    defer { server.stop() }

    let dir = TestScratch.caseDir.appendingPathComponent("term-link", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let window = OrbeWindowFake()
    let wc = try restore(
      [
        WorkspaceState(
          name: "main", rootPath: dir.path, activeTab: 0,
          tabs: [TabState(cwd: dir.path, agent: nil, explicitTitle: nil)])
      ], window: window)
    window.isKey = true
    layout(wc)

    let fakeServices = try XCTUnwrap(wc.browserSession.services as? BrowserToolsServicesFake)
    let termSurface = try XCTUnwrap(wc.activeTab?.surface)
    let initialTermFrame = termSurface.frame

    // 1. 閉鎖中に既存未 materialize タブを 1 枚置いた状態で、登録済みドメインと forceExternal を試す → 右シートを開かない。
    let existingTab = try XCTUnwrap(
      wc.browserSession.openTab(url: server.url(for: "/existing"), activate: true))
    XCTAssertTrue(wc.browserSession.runtimes.isEmpty, "閉鎖中は WebKit 未生成")
    _ = wc.browserSession.store.setExternalHandoffHost("blocked.example", enabled: true)

    let registeredURL = URL(string: "https://blocked.example/video")!
    wc.openTerminalWebURL(registeredURL, forceExternal: false)
    XCTAssertEqual(wc.browserMode, .closed, "登録済みドメインは右シートを開かない")
    XCTAssertEqual(fakeServices.openedExternalURLs, [registeredURL])

    let forcedURL = server.url(for: "/from-term")
    wc.openTerminalWebURL(forcedURL, forceExternal: true)
    XCTAssertEqual(wc.browserMode, .closed, "⌘⌥+クリック（forceExternal）は右シートを開かない")
    XCTAssertEqual(fakeServices.openedExternalURLs, [registeredURL, forcedURL])
    XCTAssertTrue(wc.browserSession.runtimes.isEmpty)

    // 2. 通常 ⌘+クリック → 先に新タブを用意してから右シートを開き、旧タブは materialize されない・端末寸法不変。
    var finishes = 0
    wc.browserView.onNavigationFinish = { finishes += 1 }
    wc.openTerminalWebURL(forcedURL, forceExternal: false)
    layout(wc)
    pumpMain(until: { finishes >= 1 }, timeout: 5, "端末クリック先ページの読込完了")

    XCTAssertEqual(wc.browserMode, .sheet)
    XCTAssertEqual(termSurface.frame, initialTermFrame, "端末の寸法を 1px も動かさない")
    XCTAssertNil(
      wc.browserSession.runtimes[existingTab.id], "前回アクティブタブを無駄に materialize しない")
    XCTAssertEqual(wc.browserSession.store.activeTab?.url, forcedURL)
    XCTAssertNotEqual(wc.browserSession.store.activeTab?.id, existingTab.id)
    XCTAssertTrue(wc.browserView.focusIsInside)
  }

  /// ブラウザ開放中（全面・右シート）の端末クリックは、現行モードを維持し、空 `TODAY` タブを再利用し、
  /// ポップオーバー・URL 編集・Find・狭幅オーバーレイ・JS ダイアログを片付けて焦点をブラウザへ移す。
  @MainActor
  func testTerminalLinkWhileBrowserOpenPreservesModeReusesEmptyTodayAndClearsChromeOverlays() throws
  {
    let server = try LocalLoopbackHTTPServer(routes: [
      "/a": "<!doctype html><title>A</title><p>a</p>",
      "/b": "<!doctype html><title>B</title><p>b</p>",
    ])
    defer { server.stop() }

    let dir = TestScratch.caseDir.appendingPathComponent("term-open", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let window = OrbeWindowFake()
    let wc = try restore(
      [
        WorkspaceState(
          name: "main", rootPath: dir.path, activeTab: 0,
          tabs: [TabState(cwd: dir.path, agent: nil, explicitTitle: nil)])
      ], window: window)
    window.isKey = true
    wc.setBrowserMode(.full, animated: false)
    var finishes = 0
    wc.browserView.onNavigationFinish = { finishes += 1 }
    wc.browserView.load(server.url(for: "/a"))
    pumpMain(until: { finishes >= 1 }, timeout: 5, "/a 完了")

    // ポップオーバー・Find・URL 編集・JS ダイアログを同時に立ててから端末クリック。
    let runtime = try XCTUnwrap(wc.browserSession.activeRuntime)
    var dialogCancelled = false
    runtime.dialogQueue.enqueue(kind: .alert(message: "wait"), originHost: "127.0.0.1") {
      if $0 == .cancel { dialogCancelled = true }
    }
    wc.browserView.openFindBar()
    wc.browserView.openPopover(.moreMenu)
    wc.browserView.beginURLEditing()

    let urlB = server.url(for: "/b")
    wc.openTerminalWebURL(urlB, forceExternal: false)
    pumpMain(until: { finishes >= 2 }, timeout: 5, "/b 完了")

    XCTAssertEqual(wc.browserMode, .full, "全面表示モードを維持する")
    XCTAssertTrue(dialogCancelled, "待機中 JS ダイアログをキャンセルする")
    XCTAssertNil(wc.browserView.popoverState)
    XCTAssertFalse(wc.browserView.isEditingURL)
    XCTAssertFalse(wc.browserView.findController.isOpen)
    XCTAssertEqual(wc.browserSession.store.activeTab?.url, urlB)

    // 空 TODAY タブが開いているときはそのタブを再利用する（余計な空タブを残さない）。
    wc.browserView.openNewTab()
    let emptyTabId = try XCTUnwrap(wc.browserSession.store.activeTab?.id)
    let countBefore = wc.browserSession.store.tabs.count
    wc.openTerminalWebURL(server.url(for: "/a"), forceExternal: false)
    pumpMain(until: { finishes >= 3 }, timeout: 5, "空タブ再利用読込完了")
    XCTAssertEqual(wc.browserSession.store.activeTab?.id, emptyTabId, "空 TODAY タブを再利用する")
    XCTAssertEqual(wc.browserSession.store.tabs.count, countBefore)
  }
}
