import AppKit
import OrbeTestSupport
import SwiftUI
import XCTest

@testable import Orbe

/// 自由スペース表示中の下端ローカルスペースボタン稼働件数ピルと 1 クリック復帰、
/// および LIVE 選択時の狭幅オーバーレイ閉鎖・実キー `⌘W`・`⋯` メニューピン留め不可・右クリック操作を守る。
extension BrowserLayerViewTests {
  /// 自由スペース表示中、下端ローカルスペースボタンへ稼働件数ピルが描画され長い workspace 名でも最大幅内に収まり、
  /// 1 クリックでローカルスペースへ復帰してブラウザへ焦点が揃う。
  func testFreeSpaceBottomLocalButtonShowsLiveCountPillAndReturnsOnSingleClick() throws {
    let hosted = hostBrowser()
    let (window, browser) = (hosted.window, hosted.browser)
    let session = browser.session
    let wsId = try XCTUnwrap(session.store.currentWorkspaceId)
    let freeSpace = try XCTUnwrap(session.store.freeSpaces.first)

    // 1. 長い workspace 名でも下端ボタン幅が最大幅上限に収まり、0 件と稼働 2 件でピル表示が切り替わる。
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

    // 2. 自由スペース表示中に LIVE 稼働 2 件＋停止 1 件を投影し、0 件時と下端バー描画が変わることを確認する。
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

    let s1 = try makeLiveServer(root: "/repo/main", port: 5173, pid: 101)
    let s2 = try makeLiveServer(root: "/repo/main", port: 5174, pid: 102)
    let s3 = try makeLiveServer(root: "/repo/main", port: 5175, pid: 103)
    session.applyLiveObservedSnapshot(BrowserLiveObservedSnapshot(running: [s1, s2, s3]))
    session.applyLiveObservedSnapshot(BrowserLiveObservedSnapshot(running: [s1, s2]))
    XCTAssertEqual(session.liveStore.runningCount(for: wsId), 2)
    flush(window)
    let sidebarLiveShot = try renderViewSnapshot(browser.sidebarHost)
    XCTAssertTrue(
      bitmapDiffers(sidebarZeroShot, sidebarLiveShot),
      "自由スペース表示中も稼働件数ピルの出現でサイドバー下端表示が更新される")

    // 3. 下端ローカルスペースボタンを実クリックすると 1 クリックでローカルスペースへ復帰する。
    let localButtonLocal = NSPoint(
      x: Theme.Layout.browserSidebarWidth - 24,
      y: browser.sidebarContainer.bounds.height - Theme.Layout.browserSidebarSwitcher / 2)
    let localButtonWindow = browser.sidebarContainer.convert(localButtonLocal, to: nil)
    clickWindowPoint(localButtonWindow, in: window)
    XCTAssertEqual(
      session.store.activeSpaceSelection, .local, "下端ローカルスペースボタンの 1 クリックでローカルスペースへ復帰する")
    XCTAssertTrue(window.firstResponder === browser)
  }

  /// LIVE 選択は狭幅オーバーレイを閉じてブラウザへ焦点を戻し、実キー `⌘W`（URL 編集中含む）は
  /// 稼働中閉鎖と停止中削除を正しく振り分け、`⋯` メニューのピン留めは無効、右クリック操作はサービス境界へ届く。
  func testLiveSidebarSelectionClosesNarrowOverlayAndCommandWAndMenuActionsWork() throws {
    let hosted = hostBrowser()
    let (window, browser) = (hosted.window, hosted.browser)
    let session = browser.session
    let services = try XCTUnwrap(session.services as? BrowserToolsServicesFake)
    let wsId = try XCTUnwrap(session.store.currentWorkspaceId)
    session.updateLiveWorkspaceTargets([
      BrowserLiveWorkspaceTarget(workspaceId: wsId, roots: ["/repo/main"])
    ])

    let sRunning = try makeLiveServer(root: "/repo/main", port: 5173, pid: 201)
    let sStopped = try makeLiveServer(root: "/repo/main", port: 8000, pid: 202)
    session.applyLiveObservedSnapshot(BrowserLiveObservedSnapshot(running: [sRunning, sStopped]))
    let running = try XCTUnwrap(session.liveStore.entries(for: wsId).first { $0.port == 5173 })
    let stopped = try XCTUnwrap(session.liveStore.entries(for: wsId).first { $0.port == 8000 })
    // 停止前に一度ランタイムを保持させる（未生成の停止カードは WebKit を起動せず開けない契約のため）。
    XCTAssertNotNil(session.selectLiveEntry(stopped.id))
    _ = try XCTUnwrap(session.ensureRuntime(for: try XCTUnwrap(session.activeTarget)))
    session.liveStore.clearActiveLive(in: wsId)
    session.applyLiveObservedSnapshot(BrowserLiveObservedSnapshot(running: [sRunning]))

    // 1. 狭幅オーバーレイ中の LIVE 選択で対象へ切り替わり、オーバーレイが閉じて焦点が戻る。
    browser.setSheetRatio(0.40)  // 400pt < 520pt
    browser.setMode(.sheet, animated: false)
    browser.focusBrowser()
    browser.toggleSidebar()
    XCTAssertTrue(browser.isSidebarOverlay)
    browser.sidebarActions.onSelectLive(running.id)
    XCTAssertEqual(session.activeLiveEntry?.id, running.id)
    XCTAssertFalse(browser.isSidebarOpen, "狭幅オーバーレイ中の LIVE 選択で自動閉鎖する")
    XCTAssertTrue(
      window.firstResponder === browser || window.firstResponder === browser.webView,
      "LIVE 選択後にブラウザ層へ焦点が戻る")
    XCTAssertEqual(browser.toolbar.displayURL?.host, "localhost:5173")

    // 2. LIVE 表示中の ⋯ メニューピン留めは無動作・トースト非表示。
    browser.openPopover(.moreMenu)
    browser.toastModel.clear()
    browser.popoverModel.moreMenuActions.onTogglePin()
    XCTAssertEqual(session.activeLiveEntry?.id, running.id)
    XCTAssertNil(browser.toastModel.message)
    browser.closePopover()

    // 3. 右クリック操作（URL コピー・外部起動）がサービス境界へ届き、停止中 LIVE では外部起動しない。
    browser.sidebarActions.onLiveMenuAction(.copyURL, running.id)
    XCTAssertEqual(services.copiedTexts.last, "http://localhost:5173/")
    browser.sidebarActions.onLiveMenuAction(.openExternal, running.id)
    XCTAssertEqual(services.openedExternalURLs.last?.absoluteString, "http://localhost:5173/")
    let externalCountBeforeStopped = services.openedExternalURLs.count
    browser.sidebarActions.onLiveMenuAction(.openExternal, stopped.id)
    XCTAssertEqual(services.openedExternalURLs.count, externalCountBeforeStopped)

    // 4. ツールバー URL 編集中からの実キー ⌘W で稼働中 LIVE を閉鎖し、停止中 LIVE は一覧削除する。
    _ = try beginAndFocusURLField(in: hosted)
    XCTAssertTrue(browser.performKeyEquivalent(with: .key("w")))
    XCTAssertFalse(browser.isEditingURL)
    XCTAssertTrue(session.liveStore.isManuallyClosed(running.endpointKey))
    XCTAssertNotNil(session.liveStore.entry(id: running.id, in: wsId))

    browser.sidebarActions.onSelectLive(stopped.id)
    XCTAssertTrue(browser.performKeyEquivalent(with: .key("w")))
    XCTAssertFalse(session.liveStore.isManuallyClosed(stopped.endpointKey))
    XCTAssertNil(session.liveStore.entry(id: stopped.id, in: wsId))
  }

  private func makeLiveServer(root: String, port: UInt16, pid: pid_t) throws
    -> BrowserLiveObservedServer
  {
    let url = try XCTUnwrap(BrowserLivePortFilter.serverURL(displayHost: "localhost", port: port))
    return BrowserLiveObservedServer(
      key: BrowserLiveObservedKey(worktreeRoot: root, port: port),
      displayHost: "localhost",
      identity: BrowserLiveProcessIdentity(pid: pid, startSec: 1, startUsec: 0),
      url: url,
      isBaseline: true)
  }
}
