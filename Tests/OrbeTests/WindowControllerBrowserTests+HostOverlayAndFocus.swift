import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 前面ホストオーバーレイ出現時のブラウザ一時状態解除（`prepareForHostOverlay`）と表示中遮断、
/// `setFocused(false)` の他アプリ往復（URL 編集保持）対下層移動（同期終了）、`windowDidBecomeKey()` の
/// `WKWebView` 焦点昇格とガード、およびローカル／自由スペース間の workspace 切替時ポップオーバー閉鎖を守る。
extension WindowControllerBrowserTests {
  /// 前面ホストオーバーレイ出現時にポップオーバー・URL 編集・リサイズドラッグ・JS ダイアログが一括解除され、
  /// 表示中はキー裁定・焦点取得・コマンド転送が遮断される。また他アプリ往復では URL 編集を維持し、
  /// 下層移動では field editor 確立前でも同期で URL 編集を終了する。
  @MainActor
  func testHostOverlayPreparesBrowserBlocksRoutingAndPreservesURLEditingAcrossAppSwitch() throws {
    let server = try LocalLoopbackHTTPServer(routes: [
      "/page": "<!doctype html><title>Page</title><p>hello</p>"
    ])
    defer { server.stop() }
    let window = OrbeWindowFake()
    let wc = try restore(
      [WorkspaceState(name: "main", rootPath: "/tmp", activeTab: 0, tabs: [Self.plain])],
      window: window)
    window.isKey = true
    let tab = try XCTUnwrap(wc.activeTab)
    wc.setBrowserMode(.sheet, animated: false)
    var finishes = 0
    wc.browserView.onNavigationFinish = { finishes += 1 }
    wc.browserView.load(server.url(for: "/page"))
    pumpMain(until: { finishes >= 1 }, timeout: 5, "ページ読込完了")

    assertPrepareForHostOverlay(wc: wc, window: window)
    assertHostOverlayBlockingAndEscapePair(wc: wc, window: window)
    try assertSetFocusedAcrossAppSwitchAndUnderlayMove(wc: wc, tab: tab, window: window)
  }

  @MainActor
  private func assertPrepareForHostOverlay(
    wc: WindowController, window: OrbeWindowFake
  ) {
    let browser = wc.browserView

    // 1. ホストオーバーレイ出現でポップオーバーが閉じる。
    browser.focusBrowser()
    browser.openPopover(.profile)
    XCTAssertTrue(browser.isPopoverOpen)
    wc.showHelp()
    XCTAssertFalse(browser.isPopoverOpen, "前面オーバーレイ出現でポップオーバーを閉じる")
    wc.dismissHelp()

    // 2. URL 編集中から前面オーバーレイ出現で URL 編集終了・同期焦点退避・焦点見た目解除が行われる。
    browser.focusBrowser()
    browser.beginURLEditing()
    XCTAssertTrue(browser.isEditingURL, "前提: URL 編集中")
    XCTAssertTrue(browser.focusIsInside, "前提: ブラウザ内に焦点がある")
    XCTAssertTrue(browser.isBrowserFocused, "前提: ブラウザ焦点見た目が点灯している")
    wc.showHelp()
    XCTAssertFalse(browser.isEditingURL, "前面オーバーレイ出現で URL 編集を外因終了する")
    XCTAssertFalse(browser.focusIsInside, "前面オーバーレイ出現でブラウザ内焦点を同期退避する")
    XCTAssertFalse(browser.isBrowserFocused, "前面オーバーレイ出現でブラウザ焦点見た目を落とす")
    XCTAssertTrue(browser.leftVeilView.isHidden)
    wc.dismissHelp()

    // 2b. 非キー状態（isBrowserFocused == false のまま URL 編集保持中）でも直接 URL 編集を終了する。
    browser.focusBrowser()
    browser.beginURLEditing()
    window.isKey = false
    XCTAssertFalse(browser.isBrowserFocused, "前提: 非キー時は非焦点見た目")
    XCTAssertTrue(browser.isEditingURL, "前提: 非キー化後も URL 編集を維持している")
    wc.showHelp()
    XCTAssertFalse(browser.isEditingURL, "非キー状態からの前面オーバーレイ出現でも URL 編集を終了する")
    wc.dismissHelp()
    window.isKey = true

    // 3. リサイズドラッグ中から前面オーバーレイ出現でドラッグ中断・カーソル復帰が行われる。
    browser.focusBrowser()
    let handle = browser.resizeHandle
    let handlePt = handle.convert(NSPoint(x: 4, y: 200), to: nil)
    NSCursor.arrow.set()
    handle.mouseDown(with: .mouse(.leftMouseDown, at: handlePt, in: window))
    XCTAssertTrue(NSCursor.current === NSCursor.resizeLeftRight, "前提: リサイズドラッグ中")
    wc.showHelp()
    XCTAssertTrue(NSCursor.current === NSCursor.arrow, "前面オーバーレイ出現でドラッグを中断しカーソル復帰")
    wc.dismissHelp()
  }

  @MainActor
  private func assertHostOverlayBlockingAndEscapePair(
    wc: WindowController, window: OrbeWindowFake
  ) {
    let browser = wc.browserView
    browser.focusBrowser()
    browser.openFindBar()
    XCTAssertTrue(browser.findController.isOpen, "前提: Find バー表示中")

    wc.showHelp()
    XCTAssertTrue(browser.findController.isOpen, "前面オーバーレイ出現では Find バーを閉じない")
    XCTAssertFalse(browser.focusIsInside)
    XCTAssertFalse(browser.ownsKeyRouting)
    let tabsBefore = wc.browserSession.store.tabs.count
    browser.focusBrowser()
    XCTAssertFalse(browser.focusIsInside, "前面オーバーレイ表示中は focusBrowser() で焦点を奪わない")
    browser.beginURLEditing()
    XCTAssertFalse(browser.isEditingURL, "前面オーバーレイ表示中は beginURLEditing() を抑止する")
    XCTAssertFalse(
      browser.commitURLEditing("https://blocked.example"),
      "前面オーバーレイ表示中は URL 確定を遮断する")
    XCTAssertFalse(
      browser.commitNewTabURL("https://blocked.example"),
      "前面オーバーレイ表示中は新タブ URL 確定を遮断する")
    XCTAssertFalse(
      browser.evaluateConsoleInput("1 + 1"),
      "前面オーバーレイ表示中は Console 評価を遮断する")
    browser.keyDown(with: keyEvent("\u{1B}", keyCode: 53, in: window))
    XCTAssertTrue(browser.findController.isOpen, "前面オーバーレイ表示中は keyDown Esc で Find バーを閉じない")
    browser.cancelOperation(nil)
    XCTAssertTrue(
      browser.findController.isOpen, "前面オーバーレイ表示中は cancelOperation で Find バーを閉じない")
    XCTAssertTrue(window.makeFirstResponder(browser))
    XCTAssertFalse(browser.isBrowserFocused, "前面オーバーレイ表示中はブラウザへ焦点が移っても焦点見た目にしない")
    window.makeFirstResponder(nil)
    browser.onWindowCommand?(.toggleBrowser)
    XCTAssertEqual(wc.browserMode, .sheet, "前面オーバーレイ表示中は onWindowCommand を遮断する")
    XCTAssertEqual(wc.browserSession.store.tabs.count, tabsBefore)
    XCTAssertEqual(wc.presentedOverlay, .help)

    // 対の確認: オーバーレイ閉鎖後は keyDown Esc / cancelOperation で Find バーが閉じ、Console 評価も通る。
    wc.dismissHelp()
    browser.keyDown(with: keyEvent("\u{1B}", keyCode: 53, in: window))
    XCTAssertFalse(browser.findController.isOpen, "オーバーレイ閉鎖後は keyDown Esc で Find バーが閉じる")
    browser.openFindBar()
    XCTAssertTrue(browser.findController.isOpen)
    browser.cancelOperation(nil)
    XCTAssertFalse(browser.findController.isOpen, "オーバーレイ閉鎖後は cancelOperation で Find バーが閉じる")
    XCTAssertTrue(browser.evaluateConsoleInput("1 + 1"), "オーバーレイ閉鎖後は Console 評価を受理する")

    wc.showHelp()
    browser.openFindBar()
    XCTAssertFalse(browser.findController.isOpen, "前面オーバーレイ表示中は openFindBar() を抑止する")
    wc.dismissHelp()
  }

  @MainActor
  private func assertSetFocusedAcrossAppSwitchAndUnderlayMove(
    wc: WindowController, tab: WorkspaceTab, window: OrbeWindowFake
  ) throws {
    let browser = wc.browserView
    browser.focusBrowser()
    browser.beginURLEditing()
    let editor = try waitEditor(in: browser.barHost, window: window, "URL 欄 field editor 確立")
    editor.string = "https://keep-on-resign.example"

    // 1. 他アプリ往復（window.isKey = false → true）: 焦点はブラウザ内に残るため URL 編集・下書きを維持。
    window.isKey = false
    XCTAssertTrue(browser.isEditingURL, "他アプリ切替（windowDidResignKey）で URL 編集を消さない")
    XCTAssertEqual(editor.string, "https://keep-on-resign.example")
    window.isKey = true
    XCTAssertTrue(browser.isEditingURL, "復帰後も URL 編集と入力下書きを維持する")
    XCTAssertTrue(window.firstResponder === editor)
    browser.cancelURLEditing()

    // 2. 下層移動（field editor 確立前の beginURLEditing 直後）: focusIsInside == false で同期終了。
    browser.focusBrowser()
    browser.beginURLEditing()
    XCTAssertTrue(browser.isEditingURL, "前提: URL 編集開始直後（field editor 未確立）")
    XCTAssertTrue(window.makeFirstResponder(tab.surface))
    XCTAssertFalse(browser.focusIsInside)
    XCTAssertFalse(browser.isEditingURL, "下層移動時は field editor 確立前でも同期で URL 編集を終了する")
  }

  /// 非キー化でポップオーバーが閉じた後の `windowDidBecomeKey()` が `BrowserLayerView` 自身の焦点を
  /// 遷移済み `WKWebView` へ昇格させ、オーバーレイ／めくり／狭幅オーバーレイ／下層焦点中は誤昇格しないこと、
  /// およびローカルスペース表示中の workspace 切替でポップオーバーが閉じることを守る。
  @MainActor
  func testWindowDidBecomeKeyPromotesSelfFocusToWebViewAndWorkspaceSwitchClosesLocalPopover() throws
  {
    let server = try LocalLoopbackHTTPServer(routes: [
      "/home": "<!doctype html><title>Home</title><p>home</p>"
    ])
    defer { server.stop() }
    let window = OrbeWindowFake()
    let wc = try restore(
      [
        WorkspaceState(name: "a", rootPath: "/tmp", activeTab: 0, tabs: [Self.plain]),
        WorkspaceState(name: "b", rootPath: "/tmp", activeTab: 0, tabs: [Self.plain]),
      ], window: window)
    window.isKey = true
    let option = OptionHoldDriver(wc)
    let wsAIndex = try XCTUnwrap(wc.workspaces.firstIndex { $0.name == "a" })
    let wsBIndex = try XCTUnwrap(wc.workspaces.firstIndex { $0.name == "b" })
    let tabA = try XCTUnwrap(wc.activeTab)

    wc.setBrowserMode(.sheet, animated: false)
    var finishes = 0
    wc.browserView.onNavigationFinish = { finishes += 1 }
    wc.browserView.load(server.url(for: "/home"))
    pumpMain(until: { finishes >= 1 }, timeout: 5, "遷移済みページ読込")
    let webView = try XCTUnwrap(wc.browserView.webView)

    assertBecomeKeyPromotionAndGuards(
      wc: wc, tab: tabA, webView: webView, option: option, window: window)
    try assertWorkspaceSwitchPopoverClosureBySpaceKind(
      wc: wc, wsAIndex: wsAIndex, wsBIndex: wsBIndex)
  }

  @MainActor
  private func assertBecomeKeyPromotionAndGuards(
    wc: WindowController, tab: WorkspaceTab, webView: NSView, option: OptionHoldDriver,
    window: OrbeWindowFake
  ) {
    let browser = wc.browserView
    browser.focusBrowser()
    browser.openPopover(.profile)
    XCTAssertTrue(window.firstResponder === browser)

    // 1. ポップオーバー表示中 → 非キー化で閉鎖（self に焦点残留）→ キー復帰で WKWebView へ昇格。
    window.isKey = false
    XCTAssertFalse(browser.isPopoverOpen, "windowDidResignKey でポップオーバーが閉じる")
    XCTAssertTrue(window.firstResponder === browser)
    window.isKey = true
    XCTAssertTrue(
      window.firstResponder === webView,
      "windowDidBecomeKey で BrowserLayerView に残留していた焦点を WKWebView へ昇格する")

    // 2. ガード: 前面オーバーレイ・めくり・狭幅オーバーレイ・下層端末焦点では昇格・奪取しない。
    XCTAssertTrue(window.makeFirstResponder(browser))
    wc.showHelp()
    window.isKey = false
    window.isKey = true
    XCTAssertFalse(window.firstResponder === webView, "前面オーバーレイ表示中は昇格しない")
    wc.dismissHelp()

    XCTAssertTrue(window.makeFirstResponder(browser))
    option.hold()
    XCTAssertTrue(browser.isPeeking, "前提: ブラウザをめくり中")
    browser.windowDidBecomeKey()
    XCTAssertTrue(window.firstResponder === browser, "めくり中は windowDidBecomeKey() で昇格しない")
    option.send([])

    browser.setSheetRatio(0.40)
    layout(wc)
    browser.setSidebarOpen(true, focusingBrowser: false)
    XCTAssertTrue(browser.isSidebarOverlay)
    XCTAssertTrue(window.makeFirstResponder(browser))
    window.isKey = false
    window.isKey = true
    XCTAssertTrue(window.firstResponder === browser, "狭幅オーバーレイ開中は背後 WKWebView へ昇格しない")
    browser.setSidebarOpen(false, focusingBrowser: false)

    XCTAssertTrue(window.makeFirstResponder(tab.surface))
    window.isKey = false
    window.isKey = true
    XCTAssertTrue(window.firstResponder === tab.surface, "下層端末焦点中はブラウザへ奪わない")
  }

  @MainActor
  private func assertWorkspaceSwitchPopoverClosureBySpaceKind(
    wc: WindowController, wsAIndex: Int, wsBIndex: Int
  ) throws {
    let browser = wc.browserView
    browser.focusBrowser()
    XCTAssertEqual(wc.browserSession.store.activeSpaceSelection, .local)
    browser.openPopover(.profile)
    XCTAssertTrue(browser.isPopoverOpen)
    wc.switchWorkspace(to: wsBIndex)
    XCTAssertFalse(browser.isPopoverOpen, "ローカルスペース表示中の workspace 切替でポップオーバーが閉じる")

    // 対照: 自由スペース表示中の workspace 切替では表示スペースが変わらないため維持する。
    let free = try XCTUnwrap(wc.browserSession.store.freeSpaces.first)
    XCTAssertTrue(wc.browserSession.selectSpace(.free(free.id)))
    browser.focusBrowser()
    browser.openPopover(.profile)
    wc.switchWorkspace(to: wsAIndex)
    XCTAssertTrue(browser.isPopoverOpen, "自由スペース表示中の workspace 切替ではポップオーバーを維持する")
    browser.closePopover()
  }

  /// 全面ブラウザ表示中に前面ホストオーバーレイを開いたとき、封じ込め境界は `nil` へ解放され、
  /// `keyViewBlockedSubtree` により背面 `model.stage`（ブラウザ層）への進入を遮断しつつ
  /// オーバーレイ内の `Tab` 移動が成立し、閉鎖後に境界が元へ復帰することを検証する。
  @MainActor
  func assertFullBrowserHostOverlayKeyLoopIsolation(
    in wc: WindowController, webView: NSView, window: OrbeWindow
  ) throws {
    XCTAssertEqual(wc.browserMode, .full)
    XCTAssertTrue(window.keyViewContainmentBoundary?() === webView)

    // 1. 複数入力欄を持つ前面オーバーレイ（新規ワークスペース作成）で境界解放・背面遮断・内部 Tab 移動を確認。
    wc.showWorkspaceCreate(name: nil)
    flush(window)
    pumpMain(
      until: { (window.firstResponder as? NSTextView)?.string == "~" },
      "前面オーバーレイのパス欄へ焦点が当たる")
    nextTurn()
    XCTAssertNil(window.keyViewContainmentBoundary?(), "前面オーバーレイ中は封じ込め境界を解放する")
    XCTAssertNil(
      wc.browserView.keyViewContainmentBoundary,
      "BrowserLayerView 単独でも前面オーバーレイ中は封じ込め境界を nil にする")
    XCTAssertTrue(
      window.keyViewBlockedSubtree?() === wc.model.stage,
      "前面オーバーレイ中は背面 stage 配下へのキービュー進入を禁止する")

    let model = try XCTUnwrap(wc.model.workspaceCreate)
    let tabEvent = keyEvent("\t", keyCode: 48, in: window)
    deliverKeyDown(tabEvent, to: window)
    flush(window)
    let nameEditor = try XCTUnwrap(window.firstResponder as? NSTextView)
    XCTAssertEqual(nameEditor.string, model.curName, "前面オーバーレイ内の Tab 移動が成立する")
    XCTAssertFalse(
      nameEditor.isDescendant(of: wc.model.stage),
      "前面オーバーレイ内 Tab 移動で背面 stage へ抜けない")

    // 2. Tab 消費を持たない前面オーバーレイ（ヘルプ）でも背面 stage へのキービュー進入を遮断する。
    wc.showHelp()
    flush(window)
    window.recalculateKeyViewLoop()
    try assertBlockedStageEntryDuringOverlay(wc.model.stage, in: window, tabEvent: tabEvent)

    // 3. オーバーレイ閉鎖後は遮断が外れ、全面ブラウザの封じ込め境界が webView へ復帰する。
    wc.dismissHelp()
    nextTurn()
    XCTAssertNil(window.keyViewBlockedSubtree?(), "オーバーレイ閉鎖後は進入禁止サブツリーを解除する")
    XCTAssertTrue(
      window.keyViewContainmentBoundary?() === webView,
      "オーバーレイ閉鎖後に全面ブラウザの封じ込め境界が復帰する")
    XCTAssertTrue(wc.browserView.keyViewContainmentBoundary === webView)
  }

  @MainActor
  private func assertBlockedStageEntryDuringOverlay(
    _ stage: NSView, in window: OrbeWindow, tabEvent: NSEvent
  ) throws {
    let root = try XCTUnwrap(window.contentView)
    let isInStage: (NSView?) -> Bool = { view in
      guard let view else { return false }
      return view === stage || view.isDescendant(of: stage)
    }
    var probe: NSView?
    var queue: [NSView] = [root]
    while let current = queue.first {
      queue.removeFirst()
      if !isInStage(current)
        && (isInStage(current.nextValidKeyView) || isInStage(current.previousValidKeyView))
      {
        probe = current
        break
      }
      queue.append(contentsOf: current.subviews)
    }
    let edgeHost = try XCTUnwrap(probe, "前提: 前面オーバーレイ外から背面 stage へ繋がるキービュー辺が存在する")

    window.makeFirstResponder(nil)
    if isInStage(edgeHost.nextValidKeyView) {
      window.selectKeyView(following: edgeHost)
      assertNotInsideStage(stage, in: window, label: "ヘルプ selectKeyView(following:)")
    }
    if isInStage(edgeHost.previousValidKeyView) {
      window.selectKeyView(preceding: edgeHost)
      assertNotInsideStage(stage, in: window, label: "ヘルプ selectKeyView(preceding:)")
    }
    for _ in 0..<6 {
      window.selectNextKeyView(nil)
      assertNotInsideStage(stage, in: window, label: "ヘルプ selectNextKeyView")
      window.selectPreviousKeyView(nil)
      assertNotInsideStage(stage, in: window, label: "ヘルプ selectPreviousKeyView")
      deliverKeyDown(tabEvent, to: window)
      assertNotInsideStage(stage, in: window, label: "ヘルプ Tab")
    }
  }

  @MainActor
  private func assertNotInsideStage(
    _ stage: NSView, in window: NSWindow, label: String
  ) {
    if let view = window.firstResponder as? NSView {
      XCTAssertFalse(
        view === stage || view.isDescendant(of: stage),
        "\(label): 前面オーバーレイ表示中に背面 stage（ブラウザ層）へ進入した")
    }
  }
}
