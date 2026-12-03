import Foundation
import XCTest

@testable import Orbe

/// `BrowserSession` への `LIVE` 統合（`BrowserActiveTarget`・別オリジン脱出・外部転送一般化・
/// 通常タブ操作時の選択解除・閉鎖と削除の分離・2 段階解放・`BrowserLayerView` の `⌘W` / ピン留め無効 / 右クリック）を検証する。
final class BrowserLiveIntegrationTests: OrbeTestCase {
  @MainActor
  final class SpyLiveMonitor: BrowserLiveMonitoring {
    var onSnapshot: ((BrowserLiveObservedSnapshot) -> Void)?
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var watchedRootsHistory: [Set<String>] = []
    private(set) var visibilityHistory: [BrowserLiveVisibility] = []

    func start() { startCount += 1 }
    func stop() { stopCount += 1 }
    func updateWatchedRoots(_ roots: Set<String>) { watchedRootsHistory.append(roots) }
    func updateVisibility(_ visibility: BrowserLiveVisibility) {
      visibilityHistory.append(visibility)
    }

    func emit(_ servers: [BrowserLiveObservedServer]) {
      onSnapshot?(BrowserLiveObservedSnapshot(running: servers))
    }
  }

  func server(
    root: String = "/repo/main",
    host: String = "localhost",
    port: UInt16,
    pid: pid_t = 100,
    isBaseline: Bool = false
  ) throws -> BrowserLiveObservedServer {
    let url = try XCTUnwrap(BrowserLivePortFilter.serverURL(displayHost: host, port: port))
    return BrowserLiveObservedServer(
      key: BrowserLiveObservedKey(worktreeRoot: root, port: port),
      displayHost: host,
      identity: BrowserLiveProcessIdentity(pid: pid, startSec: 1, startUsec: 0),
      url: url,
      isBaseline: isBaseline)
  }

  struct LiveFixture {
    let session: BrowserSession
    let monitor: SpyLiveMonitor
    let workspaceId: UUID
  }

  @MainActor
  func makeSession(
    workspaceId: UUID = UUID(),
    root: String = "/repo/main"
  ) -> LiveFixture {
    let monitor = SpyLiveMonitor()
    let store = BrowserStore.inMemory(language: .ja)
    let session = BrowserSession(store: store, liveMonitor: monitor)
    session.start(initialWorkspaceId: workspaceId, workspaceName: "orbe")
    session.updateLiveWorkspaceTargets([
      BrowserLiveWorkspaceTarget(workspaceId: workspaceId, roots: [root])
    ])
    return LiveFixture(session: session, monitor: monitor, workspaceId: workspaceId)
  }

  @MainActor
  func testMonitorLifecycleWatchedRootsAndRemovalDetachesRuntime() throws {
    let fx = makeSession(root: "/repo/wt-a")
    let (session, monitor, wsId) = (fx.session, fx.monitor, fx.workspaceId)
    XCTAssertEqual(monitor.startCount, 1)
    XCTAssertEqual(monitor.watchedRootsHistory.last, ["/repo/wt-a"])

    var autoOpened: [BrowserLiveEntry] = []
    session.onRequestLiveAutoOpen = { autoOpened.append($0) }

    monitor.emit([try server(root: "/repo/wt-a", port: 5173)])
    let entry = try XCTUnwrap(session.liveStore.entries(for: wsId).first)
    XCTAssertEqual(autoOpened.map(\.id), [entry.id])

    XCTAssertNotNil(session.selectLiveEntry(entry.id))
    let target = try XCTUnwrap(session.activeTarget)
    XCTAssertEqual(target.liveEntry?.id, entry.id)
    XCTAssertNil(session.activeStandardTab)
    let runtime = try XCTUnwrap(session.ensureRuntime(for: target))
    XCTAssertTrue(session.runtimes[entry.id] === runtime)

    // ルートから外れると即座に一覧除去・ランタイム解放・activeLiveId 解除される。
    session.updateLiveWorkspaceTargets([
      BrowserLiveWorkspaceTarget(workspaceId: wsId, roots: ["/repo/wt-other"])
    ])
    XCTAssertTrue(session.liveStore.entries(for: wsId).isEmpty)
    XCTAssertNil(session.activeLiveEntry)
    XCTAssertNil(session.runtimes[entry.id])
    XCTAssertEqual(monitor.watchedRootsHistory.last, ["/repo/wt-other"])

    session.stop()
    XCTAssertEqual(monitor.stopCount, 1)
  }

  @MainActor
  func testLoadSameOriginStaysOnLiveAndCrossOriginEscapesBeforeExternalHandoff() throws {
    let fx = makeSession()
    let (session, monitor, wsId) = (fx.session, fx.monitor, fx.workspaceId)
    let localSpace = try XCTUnwrap(session.store.currentLocalSpace)
    let pinnedURL = try XCTUnwrap(URL(string: "https://developer.apple.com/documentation"))
    let pinned = try XCTUnwrap(
      session.openTab(in: localSpace.id, section: .pinned, url: pinnedURL, activate: true))

    monitor.emit([try server(port: 5173)])
    let entry = try XCTUnwrap(session.liveStore.entries(for: wsId).first)
    XCTAssertNotNil(session.selectLiveEntry(entry.id))
    let tabsBefore = session.store.tabs(in: localSpace.id).count

    // 同一オリジン（127.0.0.1 経由の同ポート HTTP）は LIVE 上に留まる。
    let sameOrigin = try XCTUnwrap(URL(string: "http://127.0.0.1:5173/dashboard"))
    XCTAssertTrue(session.load(sameOrigin))
    XCTAssertEqual(session.activeLiveEntry?.id, entry.id)
    XCTAssertEqual(session.store.tabs(in: localSpace.id).count, tabsBefore)

    // 外部転送登録ホストへの別オリジン遷移は、転送判定より先に新規 TODAY タブへ脱出する。
    XCTAssertTrue(session.setExternalHandoffHost("www.netflix.com", enabled: true))
    let handoffURL = try XCTUnwrap(URL(string: "https://www.netflix.com/watch/1"))
    XCTAssertTrue(session.load(handoffURL))

    XCTAssertNil(session.activeLiveEntry)
    let escapedTab = try XCTUnwrap(session.activeStandardTab)
    XCTAssertEqual(escapedTab.section, .today)
    XCTAssertNotEqual(escapedTab.id, pinned.id)
    XCTAssertEqual(session.store.tab(id: pinned.id)?.url, pinnedURL, "裏の PINNED を破壊しない")
    XCTAssertNil(session.handoffStates[entry.id], "LIVE カードへ外部案内カードを重ねない")
    XCTAssertEqual(session.handoffStates[escapedTab.id]?.host, "www.netflix.com")
    XCTAssertEqual(session.liveStore.entries(for: wsId).count, 1, "LIVE カード自体は残る")
  }

  @MainActor
  func testLiveHandoffCardAndTargetBlankUseActiveTargetWithoutMutatingStore() throws {
    let fx = makeSession()
    let (session, monitor, wsId) = (fx.session, fx.monitor, fx.workspaceId)
    let localSpace = try XCTUnwrap(session.store.currentLocalSpace)
    monitor.emit([try server(port: 5173)])
    let entry = try XCTUnwrap(session.liveStore.entries(for: wsId).first)

    // localhost を外部転送登録すると、未 materialize LIVE の受動表示で待機カードが立ち WebKit を作らない。
    XCTAssertTrue(session.setExternalHandoffHost("localhost", enabled: true))
    session.setBrowserOpen(true)
    XCTAssertNotNil(session.selectLiveEntry(entry.id))
    XCTAssertNil(session.runtimes[entry.id])
    XCTAssertEqual(session.activeHandoffState?.host, "localhost")
    XCTAssertEqual(session.activeHandoffState?.openedExternally, false)
    XCTAssertTrue(session.store.tabs(in: localSpace.id).isEmpty)

    // 外部ブラウザ起動で LIVE の案内カード状態が更新される。
    XCTAssertNotNil(session.openActivePageExternally())
    XCTAssertEqual(session.activeHandoffState?.openedExternally, true)

    // 「今回だけ Orbe 内で開く」で LIVE ランタイムが生成され一時バイパスされる。
    XCTAssertTrue(session.openActiveHandoffInApp())
    XCTAssertNil(session.activeHandoffState)
    let liveRuntime = try XCTUnwrap(session.runtimes[entry.id])
    XCTAssertEqual(session.storedURL(for: entry.id), entry.url)

    // LIVE からの target="_blank"（内蔵表示）は現在ローカルスペースに新規 TODAY タブを作り activeLiveId を解除する。
    let popupURL = try XCTUnwrap(URL(string: "https://example.com/docs"))
    session.handleOpenNewTabRequest(URLRequest(url: popupURL), from: liveRuntime)
    XCTAssertNil(session.activeLiveEntry)
    let created = try XCTUnwrap(session.activeStandardTab)
    XCTAssertEqual(created.spaceId, localSpace.id)
    XCTAssertEqual(created.section, .today)
    XCTAssertEqual(created.url, popupURL)
  }

  @MainActor
  func testStandardTabOperationsClearActiveLiveIncludingUnderlyingSelectedTab() throws {
    let fx = makeSession()
    let (session, monitor, wsId) = (fx.session, fx.monitor, fx.workspaceId)
    let localSpace = try XCTUnwrap(session.store.currentLocalSpace)
    let baseTab = try XCTUnwrap(
      session.openTab(
        in: localSpace.id, section: .today, url: URL(string: "https://example.com/a"),
        activate: true))
    monitor.emit([try server(port: 4000)])
    let entry = try XCTUnwrap(session.liveStore.entries(for: wsId).first)

    // 裏で既に選択済みの通常タブを再クリックしても LIVE が解除される。
    XCTAssertNotNil(session.selectLiveEntry(entry.id))
    XCTAssertTrue(session.selectTab(baseTab.id))
    XCTAssertNil(session.activeLiveEntry)
    XCTAssertEqual(session.activeStandardTab?.id, baseTab.id)

    // openTab(activate: false) は LIVE を維持、activate: true は解除する。
    XCTAssertNotNil(session.selectLiveEntry(entry.id))
    _ = session.openTab(in: localSpace.id, section: .today, url: nil, activate: false)
    XCTAssertEqual(session.activeLiveEntry?.id, entry.id)
    let opened = try XCTUnwrap(
      session.openTab(in: localSpace.id, section: .today, url: nil, activate: true))
    XCTAssertNil(session.activeLiveEntry)
    XCTAssertEqual(session.activeStandardTab?.id, opened.id)

    // reopenClosedTab は LIVE を解除する。
    XCTAssertTrue(session.closeTab(baseTab.id, recordClosed: true))
    XCTAssertNotNil(session.selectLiveEntry(entry.id))
    XCTAssertNotNil(session.reopenClosedTab())
    XCTAssertNil(session.activeLiveEntry)

    // prepareTerminalURLTab は LIVE を解除する。
    XCTAssertNotNil(session.selectLiveEntry(entry.id))
    let termURL = try XCTUnwrap(URL(string: "https://example.com/from-term"))
    XCTAssertNotNil(session.prepareTerminalURLTab(termURL))
    XCTAssertNil(session.activeLiveEntry)
  }

  @MainActor
  func testCloseRunningVsRemoveStoppedAndProfileWorkspaceDetach() throws {
    let fx = makeSession()
    let (session, monitor, wsId) = (fx.session, fx.monitor, fx.workspaceId)
    let localSpace = try XCTUnwrap(session.store.currentLocalSpace)
    monitor.emit([try server(port: 5173), try server(port: 8000)])
    let entries = session.liveStore.entries(for: wsId)
    let running = try XCTUnwrap(entries.first { $0.port == 5173 })
    let toStop = try XCTUnwrap(entries.first { $0.port == 8000 })

    // 稼働中閉鎖は手動閉鎖集合へ登録・ランタイム解放・選択解除・一覧残置。
    XCTAssertNotNil(session.selectLiveEntry(running.id))
    _ = try XCTUnwrap(session.ensureRuntime(for: try XCTUnwrap(session.activeTarget)))
    XCTAssertNotNil(session.closeRunningLiveEntry(running.id))
    XCTAssertTrue(session.liveStore.isManuallyClosed(running.endpointKey))
    XCTAssertNil(session.runtimes[running.id])
    XCTAssertNil(session.activeLiveEntry)
    XCTAssertNotNil(session.liveStore.entry(id: running.id, in: wsId))

    // 停止済み削除は一覧除去・ランタイム解放・選択解除し、手動閉鎖集合は変えない。
    XCTAssertNotNil(session.selectLiveEntry(toStop.id))
    _ = try XCTUnwrap(session.ensureRuntime(for: try XCTUnwrap(session.activeTarget)))
    monitor.emit([try server(port: 5173)])
    XCTAssertNotNil(session.selectLiveEntry(toStop.id))
    XCTAssertNotNil(session.removeStoppedLiveEntry(toStop.id))
    XCTAssertFalse(session.liveStore.isManuallyClosed(toStop.endpointKey))
    XCTAssertNil(session.runtimes[toStop.id])
    XCTAssertNil(session.liveStore.entry(id: toStop.id, in: wsId))

    // プロファイル変更でローカルスペースの LIVE ランタイムが解放される。
    let otherProfile = try XCTUnwrap(
      session.store.profiles.first { $0.id != localSpace.profileId })
    XCTAssertNotNil(session.selectLiveEntry(running.id))
    _ = try XCTUnwrap(session.ensureRuntime(for: try XCTUnwrap(session.activeTarget)))
    XCTAssertTrue(session.setSpaceProfile(localSpace.id, profileId: otherProfile.id))
    XCTAssertNil(session.runtimes[running.id])

    // removeLocalSpace で liveStore と watchedRoots・ランタイムがすべて片づく。
    _ = try XCTUnwrap(session.ensureRuntime(for: try XCTUnwrap(session.activeTarget)))
    session.removeLocalSpace(for: wsId)
    XCTAssertTrue(session.liveStore.entries(for: wsId).isEmpty)
    XCTAssertNil(session.runtimes[running.id])
    XCTAssertEqual(monitor.watchedRootsHistory.last, [])
  }

  @MainActor
  func testLayerViewCommandWPinDisabledAndContextMenuItems() throws {
    let fx = makeSession()
    let (session, monitor, wsId) = (fx.session, fx.monitor, fx.workspaceId)
    let localization = LocalizationStore(language: .ja)
    let browser = BrowserLayerView(
      session: session, localization: localization, fontResolver: ChromeFontResolver())
    browser.reduceMotion = true
    browser.setMode(.full, animated: false)

    monitor.emit([try server(port: 3000), try server(port: 5173)])
    let e3000 = try XCTUnwrap(session.liveStore.entries(for: wsId).first { $0.port == 3000 })
    let e5173 = try XCTUnwrap(session.liveStore.entries(for: wsId).first { $0.port == 5173 })
    XCTAssertNotNil(session.selectLiveEntry(e5173.id))

    // LIVE 表示中はピン留め無効。
    let pinState = BrowserMoreMenuPopover.resolvePinState(
      activeTab: session.activeStandardTab, hasURL: true, hasUnderlyingHandoffPage: false)
    XCTAssertEqual(pinState.titleKey, .browserMorePin)
    XCTAssertFalse(pinState.isEnabled)
    browser.toggleActiveTabPin()
    XCTAssertEqual(session.activeLiveEntry?.id, e5173.id)

    // 稼働中 LIVE への ⌘W は閉鎖（一覧残置＋手動閉鎖記録）。
    browser.closeActiveTodayTab()
    XCTAssertTrue(session.liveStore.isManuallyClosed(e5173.endpointKey))
    XCTAssertNotNil(session.liveStore.entry(id: e5173.id, in: wsId))

    // 停止中 LIVE（保持中ランタイムあり）への ⌘W は一覧削除（手動閉鎖非記録）。
    XCTAssertNotNil(session.selectLiveEntry(e3000.id))
    monitor.emit([try server(port: 5173)])
    XCTAssertNotNil(session.selectLiveEntry(e3000.id))
    browser.closeActiveTodayTab()
    XCTAssertFalse(session.liveStore.isManuallyClosed(e3000.endpointKey))
    XCTAssertNil(session.liveStore.entry(id: e3000.id, in: wsId))

    // コンテキストメニュー項目構成。
    XCTAssertEqual(
      BrowserContextMenu.liveItems(isRunning: true),
      [
        .action(.open, .browserMenuLiveOpen),
        .action(.copyURL, .browserMoreCopyURL),
        .action(.openExternal, .browserMenuLiveOpenExternal),
        .separator,
        .action(.closeRunning, .browserMenuLiveClose),
      ])
    XCTAssertEqual(
      BrowserContextMenu.liveItems(isRunning: false, hasRetainedRuntime: true),
      [
        .action(.open, .browserMenuLiveOpen),
        .action(.copyURL, .browserMoreCopyURL),
        .separator,
        .action(.removeStopped, .browserMenuLiveRemove),
      ])
    XCTAssertEqual(
      BrowserContextMenu.liveItems(isRunning: false, hasRetainedRuntime: false),
      [
        .action(.copyURL, .browserMoreCopyURL),
        .separator,
        .action(.removeStopped, .browserMenuLiveRemove),
      ])
  }
}
