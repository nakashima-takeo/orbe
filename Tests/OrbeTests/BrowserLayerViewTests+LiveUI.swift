import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// 自由スペース表示中の下端ローカルスペースボタン稼働件数ピルと 1 クリック復帰、
/// LIVE 選択時の狭幅オーバーレイ閉鎖・実キー `⌘W`・裏通常タブ保護・`⋯` メニューピン留め不可・
/// 右クリック操作、および `LIVE` 内外部遷移時の Apple Handoff 非公開を守る。
extension BrowserLayerViewTests {
  /// 自由スペース表示中、下端ローカルスペースボタンへ稼働件数ピルが描画され長い workspace 名でも最大幅内に収まり、
  /// 1 クリックでローカルスペースへ復帰してブラウザへ焦点が揃う。
  func testFreeSpaceBottomLocalButtonShowsLiveCountPillAndReturnsOnSingleClick() throws {
    let ports = try LocalLoopbackHTTPServer.reserveClosedPorts(3)
    let hosted = hostBrowser()
    let (window, browser) = (hosted.window, hosted.browser)
    let session = browser.session
    let wsId = try XCTUnwrap(session.store.currentWorkspaceId)
    let freeSpace = try XCTUnwrap(session.store.freeSpaces.first)

    let longName = "orbe-enterprise-monorepo-workspace"
    let zeroButton = NSHostingView(
      rootView: BrowserLocalSpaceButton(
        workspaceName: longName, isActive: false, liveRunningCount: 0,
        localization: browser.localization, onSelect: {}))
    let liveButton = NSHostingView(
      rootView: BrowserLocalSpaceButton(
        workspaceName: longName, isActive: false, liveRunningCount: 2,
        localization: browser.localization, onSelect: {}))
    XCTAssertLessThanOrEqual(
      liveButton.fittingSize.width, Theme.Layout.browserSidebarSwitcherLocalMaxW + 0.5,
      "稼働件数ピル付きでも最大幅 112pt を超えない")
    XCTAssertGreaterThan(zeroButton.fittingSize.width, 60)

    browser.setMode(.full, animated: false)
    browser.focusBrowser()
    session.syncCurrentWorkspace(wsId, name: "orbe")
    XCTAssertTrue(session.selectSpace(.free(freeSpace.id)))
    session.updateLiveWorkspaceTargets([
      BrowserLiveWorkspaceTarget(workspaceId: wsId, roots: ["/repo/main"])
    ])
    placeOffscreen(window)
    flush(window)
    let sidebarZeroShot = try renderViewSnapshot(browser.sidebarHost)

    let s1 = try makeLiveServer(root: "/repo/main", port: ports[0], pid: 101)
    let s2 = try makeLiveServer(root: "/repo/main", port: ports[1], pid: 102)
    let s3 = try makeLiveServer(root: "/repo/main", port: ports[2], pid: 103)
    session.applyLiveObservedSnapshot(BrowserLiveObservedSnapshot(running: [s1, s2, s3]))
    session.applyLiveObservedSnapshot(BrowserLiveObservedSnapshot(running: [s1, s2]))
    XCTAssertEqual(session.liveStore.runningCount(for: wsId), 2)
    flush(window)
    let sidebarLiveShot = try renderViewSnapshot(browser.sidebarHost)
    XCTAssertTrue(
      bitmapDiffers(sidebarZeroShot, sidebarLiveShot),
      "自由スペース表示中も稼働件数ピルの出現でサイドバー下端表示が更新される")

    let localButtonLocal = NSPoint(
      x: Theme.Layout.browserSidebarWidth - 24,
      y: browser.sidebarContainer.bounds.height - Theme.Layout.browserSidebarSwitcher / 2)
    let localButtonWindow = browser.sidebarContainer.convert(localButtonLocal, to: nil)
    clickWindowPoint(localButtonWindow, in: window)
    XCTAssertEqual(
      session.store.activeSpaceSelection, .local, "下端ローカルスペースボタンの 1 クリックでローカルスペースへ復帰する")
    XCTAssertTrue(window.firstResponder === browser)
  }

  /// LIVE 選択は狭幅オーバーレイを閉じてブラウザへ焦点を戻し、裏の `.pinned` / `.today` タブを
  /// 変更・閉鎖せず、`⋯` メニューのピン留めは無効、未生成停止カード選択は無動作、右クリックはサービス境界へ届く。
  func testLiveSidebarSelectionProtectsUnderlyingTabsAndHandlesCommandWAndMenuActions() throws {
    let ports = try LocalLoopbackHTTPServer.reserveClosedPorts(4)
    let (runPort, stopPort, unretainedPort, todayPort) = (ports[0], ports[1], ports[2], ports[3])
    let hosted = hostBrowser()
    let (window, browser) = (hosted.window, hosted.browser)
    let session = browser.session
    let wsId = try XCTUnwrap(session.store.currentWorkspaceId)
    let localSpace = try XCTUnwrap(session.store.currentLocalSpace)
    session.updateLiveWorkspaceTargets([
      BrowserLiveWorkspaceTarget(workspaceId: wsId, roots: ["/repo/main"])
    ])

    let sRunning = try makeLiveServer(root: "/repo/main", port: runPort, pid: 201)
    let sStopped = try makeLiveServer(root: "/repo/main", port: stopPort, pid: 202)
    let sUnretained = try makeLiveServer(root: "/repo/main", port: unretainedPort, pid: 203)
    session.applyLiveObservedSnapshot(
      BrowserLiveObservedSnapshot(running: [sRunning, sStopped, sUnretained]))
    let running = try XCTUnwrap(session.liveStore.entries(for: wsId).first { $0.port == runPort })
    let stopped = try XCTUnwrap(session.liveStore.entries(for: wsId).first { $0.port == stopPort })
    let unretained = try XCTUnwrap(
      session.liveStore.entries(for: wsId).first { $0.port == unretainedPort })
    XCTAssertNotNil(session.selectLiveEntry(stopped.id))
    _ = try XCTUnwrap(session.ensureRuntime(for: try XCTUnwrap(session.activeTarget)))
    session.liveStore.clearActiveLive(in: wsId)
    session.applyLiveObservedSnapshot(BrowserLiveObservedSnapshot(running: [sRunning]))

    // 1. 裏に同一ホスト URL の .pinned タブを置いたまま LIVE を選択し、⋯ メニュー表示差分と非変更を守る。
    let pinnedTab = try XCTUnwrap(
      session.openTab(in: localSpace.id, section: .pinned, url: running.url, activate: true))
    browser.setMode(.full, animated: false)
    browser.focusBrowser()
    let pinnedMenuShot = try captureLiveMoreMenuSnapshot(browser: browser, window: window)
    browser.closePopover()

    XCTAssertNotNil(session.selectLiveEntry(running.id))
    let liveMenuShot = try captureLiveMoreMenuSnapshot(browser: browser, window: window)
    XCTAssertTrue(
      bitmapDiffers(pinnedMenuShot, liveMenuShot),
      "裏に .pinned タブがあっても LIVE 表示中の ⋯ メニューはピン留め解除行にならない")
    browser.toastModel.clear()
    browser.popoverModel.moreMenuActions.onTogglePin()
    XCTAssertEqual(session.store.tab(id: pinnedTab.id)?.section, .pinned, "裏の PINNED タブを降格しない")
    XCTAssertNil(browser.toastModel.message)
    browser.closePopover()

    // 2. 裏に URL 付き .today タブを置いた状態で狭幅オーバーレイ選択・ピン無効・右クリック・実キー ⌘W を検証。
    let todayURL = try XCTUnwrap(URL(string: "http://127.0.0.1:\(todayPort)/today"))
    let todayTab = try XCTUnwrap(
      session.openTab(in: localSpace.id, section: .today, url: todayURL, activate: true))
    try assertLiveNarrowOverlayMenuAndCommandW(
      hosted: hosted,
      entries: LiveUIEntries(running: running, stopped: stopped, unretained: unretained),
      underlyingToday: todayTab, workspaceId: wsId)
  }

  /// `LIVE` 表示中に同一フレームで外部公開 URL がコミットされても `appleHandoffPageContext` は `nil` を保つ。
  func testLiveAppleHandoffContextRemainsNilAfterExternalInFrameCommit() throws {
    let httpServer = try LocalLoopbackHTTPServer(routes: [
      "/": "<!doctype html><title>Live App</title><p>ok</p>"
    ])
    defer { httpServer.stop() }
    let hosted = hostBrowser()
    let browser = hosted.browser
    let session = browser.session
    let wsId = try XCTUnwrap(session.store.currentWorkspaceId)
    let localSpace = try XCTUnwrap(session.store.currentLocalSpace)
    session.updateLiveWorkspaceTargets([
      BrowserLiveWorkspaceTarget(workspaceId: wsId, roots: ["/repo/main"])
    ])
    let live = try makeLiveServer(
      root: "/repo/main", host: "127.0.0.1", port: httpServer.port, pid: 301)
    session.applyLiveObservedSnapshot(BrowserLiveObservedSnapshot(running: [live]))
    let entry = try XCTUnwrap(session.liveStore.entries(for: wsId).first)

    browser.setMode(.sheet, animated: false)
    XCTAssertNotNil(session.selectLiveEntry(entry.id))
    let liveRuntime = try XCTUnwrap(session.runtimes[entry.id])
    pumpMain(until: { liveRuntime.committedPage != nil }, timeout: 5, "LIVE ページコミット")

    let publicURL = try XCTUnwrap(URL(string: "https://docs.orbe.dev/oauth/callback"))
    liveRuntime.committedPage = BrowserTabRuntime.CommittedPage(url: publicURL, isLocalHTML: false)
    liveRuntime.title = "OAuth Callback"
    XCTAssertNil(browser.appleHandoffPageContext, "LIVE 表示中は外部 URL へ遷移しても Apple Handoff 非公開")

    // 対照確認: 通常タブでは同一の公開確定ページが Apple Handoff へ公開される。
    let standardTab = try XCTUnwrap(
      session.openTab(in: localSpace.id, section: .today, url: nil, activate: true))
    let tabRuntime = try XCTUnwrap(session.ensureRuntime(for: standardTab))
    browser.mountRuntime(tabRuntime)
    tabRuntime.committedPage = BrowserTabRuntime.CommittedPage(url: publicURL, isLocalHTML: false)
    tabRuntime.title = "OAuth Callback"
    XCTAssertEqual(browser.appleHandoffPageContext?.url, publicURL)
  }

  private struct LiveUIEntries {
    let running: BrowserLiveEntry
    let stopped: BrowserLiveEntry
    let unretained: BrowserLiveEntry
  }

  private func assertLiveNarrowOverlayMenuAndCommandW(
    hosted: Hosted,
    entries: LiveUIEntries,
    underlyingToday: BrowserTab,
    workspaceId: UUID
  ) throws {
    let (running, stopped, unretained) = (entries.running, entries.stopped, entries.unretained)
    let (window, browser) = (hosted.window, hosted.browser)
    let session = browser.session
    let services = try XCTUnwrap(session.services as? BrowserToolsServicesFake)

    browser.setSheetRatio(0.40)  // 400pt < 520pt
    browser.setMode(.sheet, animated: false)
    browser.focusBrowser()
    browser.toggleSidebar()
    XCTAssertTrue(browser.isSidebarOverlay)
    // ランタイム未生成の停止カード選択は無動作で、オーバーレイも閉じず WKWebView を作らない。
    browser.sidebarActions.onSelectLive(unretained.id)
    XCTAssertNil(session.activeLiveEntry)
    XCTAssertEqual(session.activeStandardTab?.id, underlyingToday.id)
    XCTAssertNil(session.runtimes[unretained.id])
    XCTAssertTrue(browser.isSidebarOverlay, "未生成停止カード選択で狭幅オーバーレイを閉じない")

    browser.sidebarActions.onSelectLive(running.id)
    XCTAssertEqual(session.activeLiveEntry?.id, running.id)
    XCTAssertFalse(browser.isSidebarOpen, "狭幅オーバーレイ中の LIVE 選択で自動閉鎖する")
    XCTAssertTrue(
      window.firstResponder === browser || window.firstResponder === browser.webView,
      "LIVE 選択後にブラウザ層へ焦点が戻る")
    XCTAssertEqual(browser.toolbar.displayURL?.host, "localhost:\(running.port)")

    browser.toastModel.clear()
    browser.toggleActiveTabPin()
    XCTAssertEqual(session.store.tab(id: underlyingToday.id)?.section, .today, "裏の TODAY をピンしない")
    XCTAssertNil(browser.toastModel.message)

    browser.sidebarActions.onLiveMenuAction(.copyURL, running.id)
    XCTAssertEqual(services.copiedTexts.last, running.url.absoluteString)
    browser.sidebarActions.onLiveMenuAction(.openExternal, running.id)
    XCTAssertEqual(services.openedExternalURLs.last, running.url)
    let externalCountBeforeStopped = services.openedExternalURLs.count
    browser.sidebarActions.onLiveMenuAction(.openExternal, stopped.id)
    XCTAssertEqual(services.openedExternalURLs.count, externalCountBeforeStopped)

    _ = try beginAndFocusURLField(in: hosted)
    XCTAssertTrue(browser.performKeyEquivalent(with: .key("w")))
    XCTAssertFalse(browser.isEditingURL)
    XCTAssertTrue(session.liveStore.isManuallyClosed(running.endpointKey))
    XCTAssertNotNil(session.liveStore.entry(id: running.id, in: workspaceId))
    XCTAssertNotNil(session.store.tab(id: underlyingToday.id), "LIVE 閉鎖で裏の TODAY を閉じない")
    XCTAssertTrue(session.store.closedTabs.isEmpty)

    browser.sidebarActions.onSelectLive(stopped.id)
    XCTAssertTrue(browser.performKeyEquivalent(with: .key("w")))
    XCTAssertFalse(session.liveStore.isManuallyClosed(stopped.endpointKey))
    XCTAssertNil(session.liveStore.entry(id: stopped.id, in: workspaceId))
    XCTAssertNotNil(session.store.tab(id: underlyingToday.id), "停止 LIVE 削除で裏の TODAY を閉じない")
    XCTAssertTrue(session.store.closedTabs.isEmpty)
  }

  private func captureLiveMoreMenuSnapshot(
    browser: BrowserLayerView, window: OrbeWindowFake
  ) throws -> NSBitmapImageRep {
    browser.openPopover(.moreMenu)
    flush(window)
    nextTurn()
    flush(window)
    return try renderViewSnapshot(browser.popoverHost)
  }

  private func makeLiveServer(
    root: String, host: String = "localhost", port: UInt16, pid: pid_t
  ) throws -> BrowserLiveObservedServer {
    let url = try XCTUnwrap(BrowserLivePortFilter.serverURL(displayHost: host, port: port))
    return BrowserLiveObservedServer(
      key: BrowserLiveObservedKey(
        worktreeRoot: root, baseHost: BrowserLivePortFilter.baseHost(for: host), port: port),
      displayHost: host,
      identity: BrowserLiveProcessIdentity(pid: pid, startSec: 1, startUsec: 0),
      url: url,
      isBaseline: true)
  }
}
