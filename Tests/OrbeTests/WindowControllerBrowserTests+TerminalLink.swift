import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 端末リンククリック（`WindowController.openTerminalWebURL`）の内蔵ブラウザ連動・
/// 端末寸法不変・閉鎖状態からの事前タブ準備（旧タブ誤 materialize 防止・空タブ再利用）・
/// 開放中の現行モード維持・オーバーレイ片付け・焦点復帰・`forceExternal`／登録済みドメイン直接外部送出を E2E で守る。
extension WindowControllerBrowserTests {
  /// ブラウザ閉鎖中の端末クリックは、前回アクティブタブを materialize せずにタブを用意してから
  /// 右シートを開き（空 `TODAY` タブがあれば再利用）、端末ビューの寸法を 1px も変えない。
  /// `forceExternal` と登録済みドメインは右シートを開かず外部送出する。
  @MainActor
  func testTerminalLinkClosedBrowserPreparesTabWithoutMaterializingPreviousOrResizingTerminal()
    throws
  {
    let server = try LocalLoopbackHTTPServer(routes: [
      "/from-term": "<!doctype html><title>FromTerm</title><p>ok</p>",
      "/existing": "<!doctype html><title>Existing</title><p>old</p>",
      "/reuse": "<!doctype html><title>Reuse</title><p>r</p>",
    ])
    defer { server.stop() }

    let (window, wc) = try makeTerminalLinkController(caseName: "term-link")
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

    // 3. 閉鎖中にアクティブな空 TODAY タブがあれば新規タブを増やさず再利用して右シートを開く。
    wc.setBrowserMode(.closed, animated: false)
    let emptyTab = try XCTUnwrap(wc.browserSession.openTab(url: nil, activate: true))
    let countBefore = wc.browserSession.store.tabs.count
    let reuseURL = server.url(for: "/reuse")
    wc.openTerminalWebURL(reuseURL, forceExternal: false)
    pumpMain(until: { finishes >= 2 }, timeout: 5, "閉鎖中の空 TODAY 再利用読込完了")
    XCTAssertEqual(wc.browserMode, .sheet)
    XCTAssertEqual(wc.browserSession.store.activeTab?.id, emptyTab.id, "閉鎖中も空 TODAY タブを再利用する")
    XCTAssertEqual(wc.browserSession.store.tabs.count, countBefore)
    XCTAssertEqual(wc.browserSession.store.activeTab?.url, reuseURL)
  }

  /// ブラウザ開放中（右シート・全面）の端末クリックは、直接外部転送時に現行状態と焦点を一切乱さず、
  /// 通常クリックでは現行モード維持・ポップオーバー／狭幅オーバーレイ／JS ダイアログ／Find／URL 編集の片付け・
  /// ブラウザ焦点復帰・空 `TODAY` タブ再利用を行う。
  @MainActor
  func testTerminalLinkWhileBrowserOpenPreservesModeReusesEmptyTodayAndClearsChromeOverlays() throws
  {
    let server = try LocalLoopbackHTTPServer(routes: [
      "/a": "<!doctype html><title>A</title><p>a</p>",
      "/b": "<!doctype html><title>B</title><p>b</p>",
      "/c": "<!doctype html><title>C</title><p>c</p>",
    ])
    defer { server.stop() }

    let (window, wc) = try makeTerminalLinkController(caseName: "term-open")
    window.setContentSize(NSSize(width: 960, height: 640))
    window.isKey = true
    var finishes = 0
    wc.browserView.onNavigationFinish = { finishes += 1 }

    // 1. 右シート（狭幅オーバーレイサイドバー＋ポップオーバー）での非干渉と片付け・焦点復帰。
    try assertOpenSheetOverlayCleanupAndExternalNonInterference(
      wc: wc, window: window, server: server, finishes: { finishes })

    // 2. 全面モードで JS ダイアログ・Find・URL 編集を事前消化なく個別に片付け、空 TODAY タブを再利用する。
    try assertOpenFullDialogFindURLEditCleanupAndEmptyReuse(
      wc: wc, server: server, finishes: { finishes })
  }

  @MainActor
  private func makeTerminalLinkController(caseName: String) throws -> (
    OrbeWindowFake, WindowController
  ) {
    let dir = TestScratch.caseDir.appendingPathComponent(caseName, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let window = OrbeWindowFake()
    let wc = try restore(
      [
        WorkspaceState(
          name: "main", rootPath: dir.path, activeTab: 0,
          tabs: [TabState(cwd: dir.path, agent: nil, explicitTitle: nil)])
      ], window: window)
    return (window, wc)
  }

  @MainActor
  private func assertOpenSheetOverlayCleanupAndExternalNonInterference(
    wc: WindowController, window: OrbeWindowFake, server: LocalLoopbackHTTPServer,
    finishes: () -> Int
  ) throws {
    let fakeServices = try XCTUnwrap(wc.browserSession.services as? BrowserToolsServicesFake)
    wc.setBrowserMode(.sheet, animated: false)
    wc.browserView.setSheetRatio(0.42)
    wc.browserView.setSidebarOpen(true)
    layout(wc)
    XCTAssertTrue(wc.browserView.isSidebarOverlay, "前提: 狭幅右シートでオーバーレイサイドバーが開いている")

    wc.browserView.load(server.url(for: "/a"))
    pumpMain(until: { finishes() >= 1 }, timeout: 5, "/a 完了")
    let tabAId = try XCTUnwrap(wc.browserSession.store.activeTab?.id)
    wc.browserView.setSidebarOpen(true)
    layout(wc)
    wc.browserView.openPopover(.moreMenu)
    XCTAssertTrue(wc.browserView.isSidebarOverlay, "前提: 狭幅オーバーレイ表示中")
    XCTAssertEqual(wc.browserView.popoverState, .moreMenu, "前提: ⋯ メニュー表示中")

    // 開放中の登録済みホスト・forceExternal・非 HTTP(S) はブラウザ状態（モード・タブ・ポップオーバー・オーバーレイ）を乱さない。
    _ = wc.browserSession.store.setExternalHandoffHost("blocked.example", enabled: true)
    let blockedURL = URL(string: "https://blocked.example/v")!
    let forcedURL = server.url(for: "/b")
    wc.openTerminalWebURL(blockedURL, forceExternal: false)
    wc.openTerminalWebURL(forcedURL, forceExternal: true)
    wc.openTerminalWebURL(URL(string: "mailto:dev@orbe.dev")!, forceExternal: false)
    XCTAssertEqual(fakeServices.openedExternalURLs, [blockedURL, forcedURL])
    XCTAssertEqual(wc.browserMode, .sheet)
    XCTAssertEqual(wc.browserSession.store.activeTab?.id, tabAId)
    XCTAssertEqual(wc.browserView.popoverState, .moreMenu, "直接外部転送でポップオーバーを閉じない")
    XCTAssertTrue(wc.browserView.isSidebarOverlay, "直接外部転送で狭幅オーバーレイを閉じない")

    // 通常クリック: ポップオーバーと狭幅オーバーレイを両方片付け、右シートモードを維持する。
    let beforeB = finishes()
    wc.openTerminalWebURL(forcedURL, forceExternal: false)
    pumpMain(until: { finishes() > beforeB }, timeout: 5, "/b 完了")
    XCTAssertEqual(wc.browserMode, .sheet, "右シートモードを維持する")
    XCTAssertNil(wc.browserView.popoverState, "ポップオーバーを片付ける")
    XCTAssertFalse(wc.browserView.isSidebarOverlay, "狭幅オーバーレイサイドバーを片付ける")
    XCTAssertEqual(wc.browserSession.store.activeTab?.url, forcedURL)

    // 端末側へ焦点が移っている状態からの通常クリックで、右シートのままブラウザへ焦点が戻る。
    let termSurface = try XCTUnwrap(wc.activeTab?.surface)
    XCTAssertTrue(window.makeFirstResponder(termSurface))
    XCTAssertFalse(wc.browserView.focusIsInside, "前提: 端末へ焦点がある")
    let beforeC = finishes()
    wc.openTerminalWebURL(server.url(for: "/c"), forceExternal: false)
    pumpMain(until: { finishes() > beforeC }, timeout: 5, "/c 完了")
    XCTAssertEqual(wc.browserMode, .sheet)
    XCTAssertTrue(wc.browserView.focusIsInside, "端末クリック後にブラウザへ焦点が戻る")
    XCTAssertTrue(wc.browserWasFocused)
  }

  @MainActor
  private func assertOpenFullDialogFindURLEditCleanupAndEmptyReuse(
    wc: WindowController, server: LocalLoopbackHTTPServer, finishes: () -> Int
  ) throws {
    wc.setBrowserMode(.full, animated: false)
    let runtime = try XCTUnwrap(wc.browserSession.activeRuntime)

    // 1. 待機中 JS ダイアログを事前消化せず独立に立ててから端末クリック → キャンセルされる。
    var dialogCancelled = false
    runtime.dialogQueue.enqueue(kind: .alert(message: "wait"), originHost: "127.0.0.1") {
      if $0 == .cancel { dialogCancelled = true }
    }
    XCTAssertFalse(dialogCancelled, "前提: 端末クリック直前まで JS ダイアログが待機中")
    XCTAssertNotNil(runtime.dialogQueue.current)
    let before1 = finishes()
    wc.openTerminalWebURL(server.url(for: "/a"), forceExternal: false)
    pumpMain(until: { finishes() > before1 }, timeout: 5, "JS ダイアログ片付け後の読込完了")
    XCTAssertEqual(wc.browserMode, .full, "全面表示モードを維持する")
    XCTAssertTrue(dialogCancelled, "待機中 JS ダイアログをキャンセルする")
    XCTAssertNil(runtime.dialogQueue.current)

    // 2. Find バー単体を開いた状態で端末クリック → Find バーが閉じる。
    wc.browserView.openFindBar()
    XCTAssertTrue(wc.browserView.findController.isOpen, "前提: Find バー表示中")
    let before2 = finishes()
    wc.openTerminalWebURL(server.url(for: "/b"), forceExternal: false)
    pumpMain(until: { finishes() > before2 }, timeout: 5, "Find 片付け後の読込完了")
    XCTAssertFalse(wc.browserView.findController.isOpen, "Find バーを閉じる")

    // 3. 空 TODAY タブ上で URL 編集中の状態から端末クリック → 編集終了しつつ空 TODAY タブを再利用。
    wc.browserView.openNewTab()
    let emptyTabId = try XCTUnwrap(wc.browserSession.store.activeTab?.id)
    let countBefore = wc.browserSession.store.tabs.count
    wc.browserView.beginURLEditing()
    XCTAssertTrue(wc.browserView.isEditingURL, "前提: URL 編集中")
    let before3 = finishes()
    wc.openTerminalWebURL(server.url(for: "/a"), forceExternal: false)
    pumpMain(until: { finishes() > before3 }, timeout: 5, "空タブ再利用読込完了")
    XCTAssertFalse(wc.browserView.isEditingURL, "URL 編集を終了する")
    XCTAssertEqual(wc.browserSession.store.activeTab?.id, emptyTabId, "空 TODAY タブを再利用する")
    XCTAssertEqual(wc.browserSession.store.tabs.count, countBefore)
  }

  /// 非キーウィンドウ・前面オーバーレイ・`⌥` めくり中のアクティブタブ遷移では、
  /// 外部ブラウザを無断前面起動せず受動待機カード表示に留める実配線を守る。
  @MainActor
  func testHandoffAutoOpenBlockedWhenWindowNotKeyOverlayVisibleOrPeeking() throws {
    let (window, wc) = try makeTerminalLinkController(caseName: "handoff-auto-open-gate")
    let fake = try XCTUnwrap(wc.browserSession.services as? BrowserToolsServicesFake)
    let externalURL = URL(string: "https://www.netflix.com/watch/gate")!
    window.isKey = true
    wc.setBrowserMode(.sheet, animated: false)
    XCTAssertTrue(wc.browserSession.setExternalHandoffHost("www.netflix.com", enabled: true))

    // 1. 非キーウィンドウ中は外部起動せず受動待機カードに留める。
    window.isKey = false
    XCTAssertTrue(wc.browserSession.load(externalURL))
    XCTAssertTrue(fake.openedExternalURLs.isEmpty, "非キーウィンドウ中は外部ブラウザを無断起動しない")
    XCTAssertEqual(wc.browserSession.activeHandoffState?.openedExternally, false)
    XCTAssertEqual(wc.browserSession.activeHandoffState?.isPendingBackgroundRedirect, false)

    // 2. 前面オーバーレイ表示中も外部起動せず受動待機カードに留める。
    window.isKey = true
    wc.model.overlay = .help
    XCTAssertTrue(wc.browserSession.load(externalURL))
    XCTAssertTrue(fake.openedExternalURLs.isEmpty, "前面オーバーレイ表示中は外部ブラウザを無断起動しない")
    XCTAssertEqual(wc.browserSession.activeHandoffState?.openedExternally, false)
    wc.model.overlay = .none

    // 3. ⌥ めくり中も外部起動せず受動待機カードに留める。
    let option = OptionHoldDriver(wc)
    option.hold()
    XCTAssertTrue(wc.browserPeeking)
    XCTAssertTrue(wc.browserSession.load(externalURL))
    XCTAssertTrue(fake.openedExternalURLs.isEmpty, "⌥ めくり中は外部ブラウザを無断起動しない")
    XCTAssertEqual(wc.browserSession.activeHandoffState?.openedExternally, false)
    option.send([])
    XCTAssertFalse(wc.browserPeeking)

    // 4. 対の確かめ: 前面キー窓・オーバーレイなし・非めくりなら通常通り自動起動する。
    XCTAssertTrue(wc.browserSession.load(externalURL))
    XCTAssertEqual(fake.openedExternalURLs, [externalURL])
    XCTAssertEqual(wc.browserSession.activeHandoffState?.openedExternally, true)
  }

  /// ページ由来自動転送（`.pageNavigation`）はブラウザ非焦点・ポップオーバー開・URL 欄編集・
  /// JS ダイアログ表示中・狭幅オーバーレイ表示中では外部起動せず受動待機カードへ留め、
  /// ブラウザ焦点かつ割り込みなし、および明示遷移（`.explicitLoad`）では自動起動することを守る。
  @MainActor
  func testHandoffPageNavigationAutoOpenGuardedByFocusAndChromeInterrupts() throws {
    let extServer = try LocalLoopbackHTTPServer(routes: [
      "/ext": "<!doctype html><title>Ext</title><p>ext</p>"
    ])
    let extURL = URL(string: "http://localhost:\(extServer.port)/ext")!
    let originServer = try LocalLoopbackHTTPServer(responses: [
      "/origin": .html("<!doctype html><title>Origin</title><p>ok</p>"),
      "/jump": .redirect(extURL.absoluteString),
    ])
    defer {
      extServer.stop()
      originServer.stop()
    }

    let (window, wc) = try makeTerminalLinkController(caseName: "handoff-page-nav-gate")
    window.setContentSize(NSSize(width: 960, height: 640))
    window.isKey = true
    wc.setBrowserMode(.sheet, animated: false)
    layout(wc)
    let fake = try XCTUnwrap(wc.browserSession.services as? BrowserToolsServicesFake)
    XCTAssertTrue(wc.browserSession.setExternalHandoffHost("localhost", enabled: true))

    var finishes = 0
    wc.browserView.onNavigationFinish = { finishes += 1 }
    wc.browserView.load(originServer.url(for: "/origin"))
    pumpMain(until: { finishes >= 1 }, timeout: 5, "元ページ読込完了")
    let runtime = try XCTUnwrap(wc.browserSession.activeRuntime)
    let jumpURL = originServer.url(for: "/jump")

    try assertPageNavigationInterruptGuards(
      wc: wc, window: window, runtime: runtime, fake: fake, jumpURL: jumpURL)

    // 対の確かめ 1: ブラウザ焦点かつ割り込みなしならページ由来 302 は自動起動する。
    wc.browserView.focusBrowser()
    let countBeforeAllow = fake.openedExternalURLs.count
    runtime.load(jumpURL)
    pumpMain(until: { wc.browserSession.activeHandoffState != nil }, timeout: 5, "通常 302 でカード表示")
    XCTAssertEqual(fake.openedExternalURLs.count, countBeforeAllow + 1)
    XCTAssertEqual(wc.browserSession.activeHandoffState?.openedExternally, true)
    _ = wc.browserSession.dismissActiveHandoffCard()

    // 対の確かめ 2: 端末焦点中でも明示遷移（.explicitLoad）は外部起動する。
    let termSurface = try XCTUnwrap(wc.activeTab?.surface)
    XCTAssertTrue(window.makeFirstResponder(termSurface))
    XCTAssertTrue(wc.browserSession.load(extURL))
    XCTAssertEqual(fake.openedExternalURLs.count, countBeforeAllow + 2)
    XCTAssertEqual(wc.browserSession.activeHandoffState?.openedExternally, true)
  }

  @MainActor
  private func assertPageNavigationInterruptGuards(
    wc: WindowController, window: OrbeWindowFake, runtime: BrowserTabRuntime,
    fake: BrowserToolsServicesFake, jumpURL: URL
  ) throws {
    let assertPassive: (String, () -> Void, () -> Void) -> Void = { label, setup, teardown in
      let countBefore = fake.openedExternalURLs.count
      setup()
      runtime.load(jumpURL)
      pumpMain(
        until: { wc.browserSession.activeHandoffState != nil }, timeout: 5,
        "\(label): ページ由来 302 で案内カードが出る")
      XCTAssertEqual(
        fake.openedExternalURLs.count, countBefore, "\(label): ページ由来自動転送で外部起動しない")
      XCTAssertEqual(wc.browserSession.activeHandoffState?.openedExternally, false, label)
      teardown()
      _ = wc.browserSession.dismissActiveHandoffCard()
    }

    let termSurface = try XCTUnwrap(wc.activeTab?.surface)
    assertPassive(
      "ブラウザ非焦点（端末焦点中）",
      {
        XCTAssertTrue(window.makeFirstResponder(termSurface))
        XCTAssertFalse(wc.browserView.focusIsInside)
      }, { wc.browserView.focusBrowser() })

    assertPassive(
      "ポップオーバー表示中",
      {
        wc.browserView.focusBrowser()
        wc.browserView.openPopover(.profile)
      }, { wc.browserView.closePopover() })

    assertPassive(
      "URL 欄編集中",
      {
        wc.browserView.focusBrowser()
        wc.browserView.beginURLEditing()
      }, { wc.browserView.cancelURLEditing() })

    var dialogCancelled = false
    assertPassive(
      "JS ダイアログ表示中",
      {
        wc.browserView.focusBrowser()
        runtime.dialogQueue.enqueue(kind: .alert(message: "wait"), originHost: "127.0.0.1") {
          if $0 == .cancel { dialogCancelled = true }
        }
        XCTAssertTrue(wc.browserView.hasActiveJSDialog, "前提: 302 発火前に JS ダイアログ表示中")
      }, {})
    XCTAssertTrue(dialogCancelled, "カード出現時に JS ダイアログはキャンセルされるが外部自動起動は抑止済み")

    assertPassive(
      "狭幅オーバーレイ表示中",
      {
        wc.browserView.focusBrowser()
        wc.browserView.setSheetRatio(0.42)
        wc.browserView.setSidebarOpen(true)
        layout(wc)
        XCTAssertTrue(wc.browserView.isSidebarOverlay)
      }, { wc.browserView.setSidebarOpen(false) })
  }
}
