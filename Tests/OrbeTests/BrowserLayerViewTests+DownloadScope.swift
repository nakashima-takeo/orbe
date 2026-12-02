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

    let runtimeA = try seedProfileADownloads(
      browser: browser, profileA: profileA, server: server, disconnectServer: disconnectServer)
    let scopeCtx = DownloadScopeContext(
      hosted: hosted, profileA: profileA, profileB: profileB.id, spaceB: spaceB.id,
      selectionA: selectionA, runtimeA: runtimeA, server: server, disconnectServer: disconnectServer
    )
    try assertProfileBScopeAndSilentBackgroundEvents(scopeCtx)
  }

  private struct DownloadScopeContext {
    let hosted: Hosted
    let profileA: UUID
    let profileB: UUID
    let spaceB: UUID
    let selectionA: BrowserActiveSpaceSelection
    let runtimeA: BrowserTabRuntime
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
    let (selectionA, runtimeA) = (ctx.selectionA, ctx.runtimeA)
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

    let tabB = try XCTUnwrap(session.openTab(url: nil, activate: true))
    let runtimeB = try XCTUnwrap(session.ensureRuntime(for: tabB))
    runtimeB.load(server.url(for: "/b-done"))
    pumpMain(
      until: {
        manager.items(for: profileB).contains {
          $0.filename == "b-done.txt" && $0.state == .completed
        }
      }, timeout: 8, "プロファイル B の完了ダウンロード")
    XCTAssertTrue(browser.toastModel.message?.contains("b-done.txt") == true)
    XCTAssertTrue(manager.hasFinishedItems(for: profileB))

    browser.openPopover(.downloads)
    hosted.stage.layoutSubtreeIfNeeded()
    browser.popoverModel.downloadsActions.onClearCompleted()
    XCTAssertTrue(manager.items(for: profileB).isEmpty, "アクティブプロファイル B の完了項目のみ消去")
    XCTAssertEqual(
      manager.items(for: profileA).count, 4,
      "他プロファイル A の完了・失敗・進行中項目は clearCompleted で消えない")
    XCTAssertEqual(manager.activeDownloads(for: profileA).count, 1)

    XCTAssertTrue(session.selectSpace(selectionA))
    XCTAssertEqual(session.activeProfileId, profileA)
    XCTAssertEqual(manager.activeDownloads(for: session.activeProfileId).count, 1)
    XCTAssertTrue(manager.hasFinishedItems(for: session.activeProfileId))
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
    ] {
      browser.beginURLEditing()
      _ = try waitFieldEditor(in: browser.barHost, window: window, "URL 欄編集中")
      action()
      XCTAssertFalse(browser.isEditingURL, "Console 非入力ボタン操作で URL 編集を終了する")
      XCTAssertTrue(window.firstResponder === browser.webView, "非入力ボタン操作後は WKWebView へ復帰する")
    }
    browser.consoleActions.onSelectFilter(.all)
    browser.selectConsoleTab(.console)

    browser.openFindBar()
    browser.findController.updateQuery("hello")
    XCTAssertTrue(window.makeFirstResponder(browser))
    XCTAssertFalse(browser.isEditingFind)
    browser.findBarActions.onNext()
    XCTAssertTrue(window.firstResponder === browser.webView)
    XCTAssertTrue(window.makeFirstResponder(browser))
    browser.findBarActions.onPrevious()
    XCTAssertTrue(window.firstResponder === browser.webView)
    browser.closeFindBar(focusingBrowser: true)

    browser.setConsoleOpen(false, focusingBrowser: false)
    browser.setMode(.sheet, animated: false)
    browser.setSheetRatio(0.40)  // 400pt < 520pt
    browser.setSidebarOpen(true, focusingBrowser: false)
    XCTAssertTrue(browser.isSidebarOverlay)
    browser.setConsoleOpen(true, focusingBrowser: true)
    XCTAssertFalse(browser.isSidebarOverlay, "Console 開放で狭幅オーバーレイサイドバーが自動閉鎖される")
    XCTAssertTrue(browser.consoleModel.isOpen)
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
