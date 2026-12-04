import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// ダウンロード UI・進捗カード・バッジ・通知・完了消去のプロファイル隔離および Console/Find 焦点復帰テスト。
extension BrowserLayerViewTests {
  /// ダウンロード一覧・進行中カード／バッジ・完了消去・開始／完了／失敗トーストが
  /// アクティブプロファイル単位へ隔離され、別プロファイルへ一切漏れないことを守る。
  func testDownloadsUIAndToastsAreScopedToActiveProfile() throws {
    let disconnectServer = try LocalLoopbackHTTPServer(responses: [
      "/cut": .partialBinary(
        contentType: "application/octet-stream",
        headers: [("Content-Disposition", "attachment; filename=\"a-cut.bin\"")],
        head: Data("cut".utf8), totalLength: 1024 * 1024)
    ])
    let server = try LocalLoopbackHTTPServer(responses: [
      "/a-done": .response(
        status: "200 OK", contentType: "application/octet-stream",
        headers: [("Content-Disposition", "attachment; filename=\"a-done.txt\"")],
        body: Data("a".utf8)),
      "/a-hold": .partialBinary(
        contentType: "application/octet-stream",
        headers: [("Content-Disposition", "attachment; filename=\"a-hold.bin\"")],
        head: Data("hold".utf8), totalLength: 1024 * 1024),
      "/b-done": .response(
        status: "200 OK", contentType: "application/octet-stream",
        headers: [("Content-Disposition", "attachment; filename=\"b-done.txt\"")],
        body: Data("b".utf8)),
      "/b-hold": .partialBinary(
        contentType: "application/octet-stream",
        headers: [("Content-Disposition", "attachment; filename=\"b-hold.bin\"")],
        head: Data("bhold".utf8), totalLength: 1024 * 1024),
      "/b-page": .html("<!doctype html><title>PageB</title><p>b</p>"),
    ])
    defer {
      disconnectServer.stop()
      server.stop()
    }

    let hosted = hostBrowser()
    let browser = hosted.browser
    let session = browser.session
    browser.setMode(.full, animated: false)
    browser.setSidebarOpen(true)

    let profileA = try XCTUnwrap(session.activeProfileId)
    let spaceA = try XCTUnwrap(session.store.activeSpace)
    let selectionA: BrowserActiveSpaceSelection = spaceA.kind == .local ? .local : .free(spaceA.id)
    let profileB = try XCTUnwrap(
      session.store.createProfile(name: "WorkB", color: .blue, mcpAllowed: false, now: Date())
        .value)
    let spaceB = try XCTUnwrap(
      session.createFreeSpace(name: "SpaceB", icon: .globe, profileId: profileB.id))

    // 0 件基準描画を確定済みページ 1 枚の状態（プロファイル B）で先に取得する。
    XCTAssertTrue(session.selectSpace(.free(spaceB.id)))
    let tabB = try XCTUnwrap(session.openTab(url: nil, activate: true))
    let runtimeB = try XCTUnwrap(session.ensureRuntime(for: tabB))
    let bPageURL = server.url(for: "/b-page")
    runtimeB.load(bPageURL)
    pumpMain(
      until: { runtimeB.committedURL == bPageURL && !runtimeB.isLoading }, timeout: 6, "B 基準ページ")
    let baselineB = try captureDownloadUISnapshots(in: hosted)

    XCTAssertTrue(session.selectSpace(selectionA))
    let runtimeA = try seedProfileADownloads(
      browser: browser, profileA: profileA, server: server, disconnectServer: disconnectServer)
    let scopeCtx = DownloadScopeContext(
      hosted: hosted, profileA: profileA, profileB: profileB.id, spaceB: spaceB.id,
      selectionA: selectionA, runtimeA: runtimeA, runtimeB: runtimeB, baselineB: baselineB,
      server: server, disconnectServer: disconnectServer)
    try assertProfileBScopeAndSilentBackgroundEvents(scopeCtx)
  }

  private struct DownloadUISnapshots {
    let downloadsPopover: NSBitmapImageRep
    let moreMenuPopover: NSBitmapImageRep
    let sidebar: NSBitmapImageRep
  }

  private struct DownloadScopeContext {
    let hosted: Hosted
    let profileA: UUID
    let profileB: UUID
    let spaceB: UUID
    let selectionA: BrowserActiveSpaceSelection
    let runtimeA: BrowserTabRuntime
    let runtimeB: BrowserTabRuntime
    let baselineB: DownloadUISnapshots
    let server: LocalLoopbackHTTPServer
    let disconnectServer: LocalLoopbackHTTPServer
  }

  private func seedProfileADownloads(
    browser: BrowserLayerView, profileA: UUID, server: LocalLoopbackHTTPServer,
    disconnectServer: LocalLoopbackHTTPServer
  ) throws -> BrowserTabRuntime {
    let session = browser.session
    let manager = session.downloadManager
    let tabA = try XCTUnwrap(session.openTab(url: nil, activate: true))
    let runtimeA = try XCTUnwrap(session.ensureRuntime(for: tabA))
    runtimeA.load(server.url(for: "/a-done"))
    pumpMain(
      until: {
        manager.items(for: profileA).contains {
          $0.filename == "a-done.txt" && $0.state == .completed
        }
      }, timeout: 8, "プロファイル A の完了ダウンロード")
    XCTAssertTrue(
      browser.toastModel.message?.contains("a-done.txt") == true,
      "アクティブプロファイルの完了はトースト表示")

    let holdTabA = try XCTUnwrap(session.openTab(url: nil, activate: false))
    let holdRuntimeA = try XCTUnwrap(session.ensureRuntime(for: holdTabA))
    holdRuntimeA.load(server.url(for: "/a-hold"))
    let cutTabA = try XCTUnwrap(session.openTab(url: nil, activate: false))
    let cutRuntimeA = try XCTUnwrap(session.ensureRuntime(for: cutTabA))
    cutRuntimeA.load(disconnectServer.url(for: "/cut"))
    pumpMain(
      until: { manager.activeDownloads(for: profileA).count == 2 }, timeout: 8,
      "プロファイル A で 2 件が進行中になる")
    return runtimeA
  }

  private func assertProfileBScopeAndSilentBackgroundEvents(_ ctx: DownloadScopeContext) throws {
    let (hosted, profileA, profileB, spaceB) = (ctx.hosted, ctx.profileA, ctx.profileB, ctx.spaceB)
    let runtimeA = ctx.runtimeA
    let (server, disconnectServer) = (ctx.server, ctx.disconnectServer)
    let browser = hosted.browser
    let session = browser.session
    let manager = session.downloadManager
    XCTAssertTrue(session.selectSpace(.free(spaceB)))
    XCTAssertEqual(session.activeProfileId, profileB)
    XCTAssertTrue(manager.items(for: profileB).isEmpty)
    XCTAssertTrue(manager.activeDownloads(for: profileB).isEmpty)
    XCTAssertFalse(manager.hasFinishedItems(for: profileB))
    XCTAssertTrue(manager.items(for: nil).isEmpty)
    XCTAssertTrue(manager.activeDownloads(for: nil).isEmpty)
    XCTAssertFalse(manager.hasFinishedItems(for: nil))

    // 実レンダリング 3 ビュー: A に進行中＋完了がある状態で B 表示時は 0 件基準描画と完全一致する。
    let isolatedB = try captureDownloadUISnapshots(in: hosted)
    XCTAssertFalse(
      bitmapDiffers(ctx.baselineB.downloadsPopover, isolatedB.downloadsPopover),
      "Downloads ポップオーバーは他プロファイル A の項目を描画しない")
    XCTAssertFalse(
      bitmapDiffers(ctx.baselineB.moreMenuPopover, isolatedB.moreMenuPopover),
      "⋯ メニューは他プロファイル A の進行中バッジを描画しない")
    XCTAssertFalse(
      bitmapDiffers(ctx.baselineB.sidebar, isolatedB.sidebar),
      "サイドバーは他プロファイル A の進行中進捗カードを描画しない")

    browser.toastModel.clear()
    runtimeA.load(server.url(for: "/a-done"))
    pumpMain(
      until: { manager.items(for: profileA).filter { $0.state == .completed }.count == 2 },
      timeout: 8, "裏プロファイル A の追加完了")
    XCTAssertNil(browser.toastModel.message, "非アクティブプロファイルの開始・完了ではトーストを出さない")

    disconnectServer.stop()
    pumpMain(
      until: {
        manager.items(for: profileA).contains {
          if case .failed = $0.state { return $0.filename == "a-cut.bin" }
          return false
        }
      }, timeout: 8, "裏プロファイル A の切断失敗")
    XCTAssertNil(browser.toastModel.message, "非アクティブプロファイルの失敗でもトーストを出さない")

    try assertProfileBActiveRenderingAndClearCompleted(ctx)
  }

  private func assertProfileBActiveRenderingAndClearCompleted(_ ctx: DownloadScopeContext) throws {
    let (hosted, profileA, profileB) = (ctx.hosted, ctx.profileA, ctx.profileB)
    let browser = hosted.browser
    let session = browser.session
    let manager = session.downloadManager

    ctx.runtimeB.load(ctx.server.url(for: "/b-done"))
    pumpMain(
      until: {
        manager.items(for: profileB).contains {
          $0.filename == "b-done.txt" && $0.state == .completed
        }
      }, timeout: 8, "プロファイル B の完了ダウンロード")
    XCTAssertTrue(browser.toastModel.message?.contains("b-done.txt") == true)
    XCTAssertTrue(manager.hasFinishedItems(for: profileB))

    ctx.runtimeB.load(ctx.server.url(for: "/b-hold"))
    pumpMain(
      until: { manager.activeDownloads(for: profileB).count == 1 }, timeout: 8,
      "プロファイル B の進行中ダウンロード")

    // 対の確かめ: B 自身に完了＋進行中があるときは 3 ビューすべて 0 件基準から差分が出る。
    let activeB = try captureDownloadUISnapshots(in: hosted)
    XCTAssertTrue(
      bitmapDiffers(ctx.baselineB.downloadsPopover, activeB.downloadsPopover),
      "対の確かめ: アクティブプロファイル B の項目は Downloads ポップオーバーへ描画される")
    XCTAssertTrue(
      bitmapDiffers(ctx.baselineB.moreMenuPopover, activeB.moreMenuPopover),
      "対の確かめ: アクティブプロファイル B の進行中バッジは ⋯ メニューへ描画される")
    XCTAssertTrue(
      bitmapDiffers(ctx.baselineB.sidebar, activeB.sidebar),
      "対の確かめ: アクティブプロファイル B の進捗カードはサイドバーへ描画される")

    let holdBId = try XCTUnwrap(manager.activeDownloads(for: profileB).first?.id)
    manager.cancel(holdBId)

    browser.openPopover(.downloads)
    hosted.stage.layoutSubtreeIfNeeded()
    browser.popoverModel.downloadsActions.onClearCompleted()
    XCTAssertTrue(manager.items(for: profileB).isEmpty, "アクティブプロファイル B の完了項目のみ消去")
    XCTAssertEqual(
      manager.items(for: profileA).count, 4,
      "他プロファイル A の完了・失敗・進行中項目は clearCompleted で消えない")
    XCTAssertEqual(manager.activeDownloads(for: profileA).count, 1)

    XCTAssertTrue(session.selectSpace(ctx.selectionA))
    XCTAssertEqual(session.activeProfileId, profileA)
    XCTAssertEqual(manager.activeDownloads(for: session.activeProfileId).count, 1)
    XCTAssertTrue(manager.hasFinishedItems(for: session.activeProfileId))
  }

  private func captureDownloadUISnapshots(in hosted: Hosted) throws -> DownloadUISnapshots {
    let (window, browser) = (hosted.window, hosted.browser)
    browser.closePopover()
    flush(window)
    nextTurn()
    let sidebar = try renderViewSnapshot(browser.sidebarHost)

    browser.openPopover(.downloads)
    flush(window)
    nextTurn()
    let downloads = try renderViewSnapshot(browser.popoverHost)

    browser.openPopover(.moreMenu)
    flush(window)
    nextTurn()
    let moreMenu = try renderViewSnapshot(browser.popoverHost)
    browser.closePopover()
    return DownloadUISnapshots(
      downloadsPopover: downloads, moreMenuPopover: moreMenu, sidebar: sidebar)
  }

  func assertConsoleAndFindNonInputFocusAndNarrowOverlay(
    browser: BrowserLayerView, window: OrbeWindowFake
  ) throws {
    browser.selectConsoleTab(.console)
    for action in [
      { browser.consoleActions.onSelectFilter(.errors) },
      { browser.consoleActions.onClear() },
      { browser.consoleActions.onOpenSafariInspector() },
      { browser.consoleActions.onSelectTab(.network) },
      { browser.consoleActions.onSelectTab(.network) },
    ] {
      browser.beginURLEditing()
      _ = try waitFieldEditor(in: browser.barHost, window: window, "URL 欄編集中")
      action()
      XCTAssertFalse(browser.isEditingURL, "Console 非入力ボタン操作で URL 編集を終了する")
      XCTAssertTrue(window.firstResponder === browser.webView, "非入力ボタン操作後は WKWebView へ復帰する")
    }
    browser.consoleActions.onSelectFilter(.all)
    browser.selectConsoleTab(.console)

    // Console 評価欄編集中にフィルタ・クリアを押しても評価欄の編集焦点を奪わない。
    flush(window)
    let evalField = try XCTUnwrap(findPopoverTextField(in: browser.consoleDrawerHost))
    XCTAssertTrue(window.makeFirstResponder(evalField))
    let evalEditor = try XCTUnwrap(window.firstResponder as? NSTextView)
    XCTAssertTrue(browser.isEditingConsoleEval)
    browser.consoleActions.onSelectFilter(.errors)
    XCTAssertTrue(window.firstResponder === evalEditor, "Console 評価欄編集中はフィルタ切替で焦点を奪わない")
    browser.consoleActions.onClear()
    XCTAssertTrue(window.firstResponder === evalEditor, "Console 評価欄編集中はクリア操作で焦点を奪わない")
    browser.consoleActions.onSelectFilter(.all)

    // Find 欄編集中は次へ・前へで編集焦点を維持し、非編集中は WKWebView へ揃える。
    browser.openFindBar()
    browser.findController.updateQuery("hello")
    let findEditor = try waitFieldEditor(in: browser.findBarHost, window: window, "Find 欄編集中")
    browser.findBarActions.onNext()
    XCTAssertTrue(window.firstResponder === findEditor, "Find 欄編集中は次へ押下で編集焦点を維持する")
    browser.findBarActions.onPrevious()
    XCTAssertTrue(window.firstResponder === findEditor, "Find 欄編集中は前へ押下で編集焦点を維持する")
    XCTAssertTrue(window.makeFirstResponder(browser))
    XCTAssertFalse(browser.isEditingFind)
    browser.findBarActions.onNext()
    XCTAssertTrue(window.firstResponder === browser.webView)
    XCTAssertTrue(window.makeFirstResponder(browser))
    browser.findBarActions.onPrevious()
    XCTAssertTrue(window.firstResponder === browser.webView)
    browser.closeFindBar(focusingBrowser: true)

    // setConsoleOpen(true) は狭幅オーバーレイを自動閉鎖して WKWebView へ揃え、close では閉じない非対称。
    browser.setConsoleOpen(false, focusingBrowser: false)
    browser.setMode(.sheet, animated: false)
    browser.setSheetRatio(0.40)  // 400pt < 520pt
    browser.setSidebarOpen(true, focusingBrowser: false)
    XCTAssertTrue(browser.isSidebarOverlay)
    browser.setConsoleOpen(true, focusingBrowser: true)
    XCTAssertFalse(browser.isSidebarOverlay, "Console 開放で狭幅オーバーレイサイドバーが自動閉鎖される")
    XCTAssertTrue(browser.consoleModel.isOpen)
    XCTAssertTrue(window.firstResponder === browser.webView)
    browser.setSidebarOpen(true, focusingBrowser: false)
    XCTAssertTrue(browser.isSidebarOverlay)
    browser.setConsoleOpen(false, focusingBrowser: false)
    XCTAssertTrue(browser.isSidebarOverlay, "Console 閉鎖では狭幅オーバーレイを閉じない")
    browser.setMode(.full, animated: false)
    browser.setSidebarOpen(false, focusingBrowser: false)
  }

  func waitFieldEditor(in host: NSView, window: NSWindow, _ label: String) throws -> NSTextView {
    flush(window)
    pumpMain(
      until: { (window.firstResponder as? NSTextView)?.isDescendant(of: host) == true },
      timeout: 5, label)
    return try XCTUnwrap(window.firstResponder as? NSTextView)
  }
}
