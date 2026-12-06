import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `BrowserSession` への `LIVE` 統合（`BrowserActiveTarget`・別オリジン脱出・外部転送一般化・
/// 通常タブ操作時の選択解除・空 `TODAY` タブ非再利用・閉鎖と削除の分離・2 段階解放・
/// `BrowserLayerView` の `⌘W` / ピン留め無効 / 右クリック）を検証する。
extension BrowserSessionTests {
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

  func makeLiveServer(
    root: String = "/repo/main",
    host: String = "localhost",
    port: UInt16,
    pid: pid_t = 100,
    isBaseline: Bool = false
  ) throws -> BrowserLiveObservedServer {
    let url = try XCTUnwrap(BrowserLivePortFilter.serverURL(displayHost: host, port: port))
    return BrowserLiveObservedServer(
      key: BrowserLiveObservedKey(
        worktreeRoot: root, baseHost: BrowserLivePortFilter.baseHost(for: host), port: port),
      displayHost: host,
      identity: BrowserLiveProcessIdentity(pid: pid, startSec: 1, startUsec: 0),
      url: url,
      isBaseline: isBaseline)
  }

  struct LiveFixture {
    let session: BrowserSession
    let monitor: SpyLiveMonitor
    let services: BrowserToolsServicesFake
    let workspaceId: UUID
  }

  func makeLiveSession(
    workspaceId: UUID = UUID(),
    roots: Set<String> = ["/repo/main"]
  ) -> LiveFixture {
    let monitor = SpyLiveMonitor()
    let services = BrowserToolsServicesFake()
    let store = BrowserStore.inMemory(language: .ja)
    let session = BrowserSession(store: store, liveMonitor: monitor, services: services)
    session.start(initialWorkspaceId: workspaceId, workspaceName: "orbe")
    session.updateLiveWorkspaceTargets([
      BrowserLiveWorkspaceTarget(workspaceId: workspaceId, roots: roots)
    ])
    return LiveFixture(
      session: session, monitor: monitor, services: services, workspaceId: workspaceId)
  }

  func testMonitorLifecycleWatchedRootsAndRemovalDetachesRuntime() throws {
    let port = try LocalLoopbackHTTPServer.reserveClosedPort()
    let fx = makeLiveSession(roots: ["/repo/wt-a"])
    let (session, monitor, wsId) = (fx.session, fx.monitor, fx.workspaceId)
    XCTAssertEqual(monitor.startCount, 1)
    XCTAssertEqual(monitor.watchedRootsHistory.last, ["/repo/wt-a"])

    var autoOpened: [BrowserLiveEntry] = []
    session.onRequestLiveAutoOpen = { autoOpened.append($0) }

    monitor.emit([try makeLiveServer(root: "/repo/wt-a", port: port)])
    let entry = try XCTUnwrap(session.liveStore.entries(for: wsId).first)
    XCTAssertEqual(autoOpened.map(\.id), [entry.id])

    XCTAssertNotNil(session.selectLiveEntry(entry.id))
    let target = try XCTUnwrap(session.activeTarget)
    XCTAssertEqual(target.liveEntry?.id, entry.id)
    XCTAssertNil(session.activeStandardTab)
    let runtime = try XCTUnwrap(session.ensureRuntime(for: target))
    XCTAssertTrue(session.runtimes[entry.id] === runtime)
    XCTAssertEqual(session.liveStore.retainedRuntimeIds, [entry.id])

    // ルートから外れると即座に一覧除去・ランタイム 2 段階解放・activeLiveId 解除される。
    session.updateLiveWorkspaceTargets([
      BrowserLiveWorkspaceTarget(workspaceId: wsId, roots: ["/repo/wt-other"])
    ])
    XCTAssertTrue(session.liveStore.entries(for: wsId).isEmpty)
    XCTAssertNil(session.activeLiveEntry)
    XCTAssertNil(session.runtimes[entry.id])
    XCTAssertTrue(session.liveStore.retainedRuntimeIds.isEmpty)
    XCTAssertTrue(runtime.isInvalidated)
    XCTAssertEqual(monitor.watchedRootsHistory.last, ["/repo/wt-other"])

    session.stop()
    XCTAssertEqual(monitor.stopCount, 1)
  }

  func testLoadSameOriginStaysOnLiveAndCrossOriginEscapesBeforeExternalHandoff() throws {
    let ports = try LocalLoopbackHTTPServer.reserveClosedPorts(2)
    let (livePort, pinnedPort) = (ports[0], ports[1])
    let fx = makeLiveSession()
    let (session, monitor, wsId) = (fx.session, fx.monitor, fx.workspaceId)
    let localSpace = try XCTUnwrap(session.store.currentLocalSpace)
    let pinnedURL = try XCTUnwrap(URL(string: "http://127.0.0.1:\(pinnedPort)/pinned"))
    let pinned = try XCTUnwrap(
      session.openTab(in: localSpace.id, section: .pinned, url: pinnedURL, activate: true))

    monitor.emit([try makeLiveServer(port: livePort)])
    let entry = try XCTUnwrap(session.liveStore.entries(for: wsId).first)
    XCTAssertNotNil(session.selectLiveEntry(entry.id))
    let tabsBefore = session.store.tabs(in: localSpace.id).count

    // 同一オリジン（127.0.0.1 経由の同ポート HTTP）は LIVE 上に留まる。
    let sameOrigin = try XCTUnwrap(URL(string: "http://127.0.0.1:\(livePort)/dashboard"))
    XCTAssertTrue(session.load(sameOrigin))
    XCTAssertEqual(session.activeLiveEntry?.id, entry.id)
    XCTAssertEqual(session.store.tabs(in: localSpace.id).count, tabsBefore)

    // 外部転送登録ホストへの別オリジン遷移は、転送判定より先に新規 TODAY タブへ脱出する。
    XCTAssertTrue(session.setExternalHandoffHost("handoff.example", enabled: true))
    let handoffURL = try XCTUnwrap(URL(string: "https://handoff.example/watch/1"))
    XCTAssertTrue(session.load(handoffURL))

    XCTAssertNil(session.activeLiveEntry)
    let escapedTab = try XCTUnwrap(session.activeStandardTab)
    XCTAssertEqual(escapedTab.section, .today)
    XCTAssertNotEqual(escapedTab.id, pinned.id)
    XCTAssertEqual(session.store.tab(id: pinned.id)?.url, pinnedURL, "裏の PINNED を破壊しない")
    XCTAssertNil(session.handoffStates[entry.id], "LIVE カードへ外部案内カードを重ねない")
    XCTAssertEqual(session.handoffStates[escapedTab.id]?.host, "handoff.example")
    XCTAssertEqual(session.liveStore.entries(for: wsId).count, 1, "LIVE カード自体は残る")
  }

  func testLiveHandoffCardNavigationDismissAndTargetBlankWithoutMutatingStore() throws {
    let httpServer = try LocalLoopbackHTTPServer(routes: [
      "/": "<!doctype html><title>Live Home</title><p>home</p>",
      "/docs": "<!doctype html><title>Docs</title><p>docs</p>",
    ])
    defer { httpServer.stop() }
    let fx = makeLiveSession()
    let (session, monitor, wsId) = (fx.session, fx.monitor, fx.workspaceId)
    let localSpace = try XCTUnwrap(session.store.currentLocalSpace)
    var displayedRuntimes: [BrowserTabRuntime?] = []
    session.onActiveDisplayChange = { runtime, _ in displayedRuntimes.append(runtime) }

    monitor.emit([try makeLiveServer(host: "127.0.0.1", port: httpServer.port)])
    let entry = try XCTUnwrap(session.liveStore.entries(for: wsId).first)

    // 127.0.0.1 を外部転送登録すると、未 materialize LIVE の受動表示で待機カードが立ち WebKit を作らない。
    XCTAssertTrue(session.setExternalHandoffHost("127.0.0.1", enabled: true))
    session.setBrowserOpen(true)
    XCTAssertNotNil(session.selectLiveEntry(entry.id))
    XCTAssertNil(session.runtimes[entry.id])
    XCTAssertEqual(session.activeHandoffState?.host, "127.0.0.1")
    XCTAssertEqual(session.activeHandoffState?.openedExternally, false)
    XCTAssertTrue(session.store.tabs(in: localSpace.id).isEmpty)

    XCTAssertNotNil(session.openActivePageExternally())
    XCTAssertEqual(session.activeHandoffState?.openedExternally, true)

    // 「今回だけ Orbe 内で開く」で LIVE ランタイムが生成され実ループバックページをコミットする。
    XCTAssertTrue(session.openActiveHandoffInApp())
    XCTAssertNil(session.activeHandoffState)
    let liveRuntime = try XCTUnwrap(session.runtimes[entry.id])
    XCTAssertEqual(session.storedURL(for: entry.id), entry.url)
    pumpMain(until: { liveRuntime.committedPage != nil }, timeout: 5, "LIVE ページの初回コミット")

    // LIVE ページ内遷移で外部転送案内カードを表示し（DB 非書込）、dismiss で元 LIVE ページへ復帰する。
    XCTAssertTrue(session.setExternalHandoffHost("handoff.example", enabled: true))
    let redirectURL = try XCTUnwrap(URL(string: "https://handoff.example/sso"))
    XCTAssertTrue(session.handleWebKitMainFrameNavigation(redirectURL, for: liveRuntime))
    XCTAssertEqual(session.activeHandoffState?.host, "handoff.example")
    XCTAssertEqual(session.activeHandoffState?.hasUnderlyingPage, true)
    XCTAssertEqual(session.activeHandoffState?.openedExternally, true)
    XCTAssertEqual(fx.services.openedExternalURLs.last, redirectURL)
    XCTAssertTrue(session.store.tabs(in: localSpace.id).isEmpty, "LIVE の案内カード表示は DB へ書込まない")

    displayedRuntimes.removeAll()
    XCTAssertTrue(session.dismissActiveHandoffCard())
    XCTAssertNil(session.activeHandoffState)
    XCTAssertEqual(session.activeLiveEntry?.id, entry.id)
    XCTAssertTrue(
      (displayedRuntimes.last ?? nil) === liveRuntime, "案内カード閉鎖で元 LIVE ランタイムへ復帰")
    XCTAssertEqual(liveRuntime.committedURL, entry.url)

    // LIVE からの target="_blank"（内蔵表示）は現在ローカルスペースに新規 TODAY タブを作り activeLiveId を解除する。
    XCTAssertTrue(session.setExternalHandoffHost("127.0.0.1", enabled: false))
    let popupURL = httpServer.url(for: "/docs")
    session.handleOpenNewTabRequest(URLRequest(url: popupURL), from: liveRuntime)
    XCTAssertNil(session.activeLiveEntry)
    let created = try XCTUnwrap(session.activeStandardTab)
    XCTAssertEqual(created.spaceId, localSpace.id)
    XCTAssertEqual(created.section, .today)
    XCTAssertEqual(created.url, popupURL)
  }

  func testStandardTabOperationsClearActiveLiveAndDoNotReuseHiddenEmptyTodayTab() throws {
    let ports = try LocalLoopbackHTTPServer.reserveClosedPorts(3)
    let (livePort, basePort, termPort) = (ports[0], ports[1], ports[2])
    let fx = makeLiveSession()
    let (session, monitor, wsId) = (fx.session, fx.monitor, fx.workspaceId)
    let localSpace = try XCTUnwrap(session.store.currentLocalSpace)
    let baseURL = try XCTUnwrap(URL(string: "http://127.0.0.1:\(basePort)/a"))
    let baseTab = try XCTUnwrap(
      session.openTab(in: localSpace.id, section: .today, url: baseURL, activate: true))
    monitor.emit([try makeLiveServer(port: livePort)])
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
    let emptyActive = try XCTUnwrap(
      session.openTab(in: localSpace.id, section: .today, url: nil, activate: true))
    XCTAssertNil(session.activeLiveEntry)
    XCTAssertEqual(session.activeStandardTab?.id, emptyActive.id)

    // LIVE 表示中は裏に未遷移の空 TODAY タブが選択済みでも再利用せず新規 TODAY タブを作る。
    XCTAssertNotNil(session.selectLiveEntry(entry.id))
    let termURL = try XCTUnwrap(URL(string: "http://127.0.0.1:\(termPort)/from-term"))
    let prepared = try XCTUnwrap(session.prepareTerminalURLTab(termURL))
    XCTAssertNil(session.activeLiveEntry)
    XCTAssertNotEqual(prepared.id, emptyActive.id, "LIVE 表示中は裏の空 TODAY タブを再利用しない")
    XCTAssertEqual(prepared.section, .today)
    XCTAssertEqual(prepared.url, termURL)
    XCTAssertNil(session.store.tab(id: emptyActive.id)?.url, "裏の空 TODAY タブは未遷移のまま残る")

    // reopenClosedTab は LIVE を解除する。
    XCTAssertTrue(session.closeTab(baseTab.id, recordClosed: true))
    XCTAssertNotNil(session.selectLiveEntry(entry.id))
    XCTAssertNotNil(session.reopenClosedTab())
    XCTAssertNil(session.activeLiveEntry)
  }

  func testCloseRunningVsRemoveStoppedAndProfileWorkspaceDetach() throws {
    let ports = try LocalLoopbackHTTPServer.reserveClosedPorts(2)
    let (runningPort, stoppedPort) = (ports[0], ports[1])
    let fx = makeLiveSession()
    let (session, monitor, wsId) = (fx.session, fx.monitor, fx.workspaceId)
    let localSpace = try XCTUnwrap(session.store.currentLocalSpace)
    monitor.emit([
      try makeLiveServer(port: runningPort), try makeLiveServer(port: stoppedPort),
    ])
    let entries = session.liveStore.entries(for: wsId)
    let running = try XCTUnwrap(entries.first { $0.port == runningPort })
    let toStop = try XCTUnwrap(entries.first { $0.port == stoppedPort })

    // 稼働中閉鎖は手動閉鎖集合へ登録・ランタイム 2 段階解放・選択解除・一覧残置。
    XCTAssertNotNil(session.selectLiveEntry(running.id))
    let runningRuntime = try XCTUnwrap(
      session.ensureRuntime(for: try XCTUnwrap(session.activeTarget)))
    XCTAssertTrue(session.liveStore.retainedRuntimeIds.contains(running.id))
    XCTAssertNotNil(session.closeRunningLiveEntry(running.id))
    XCTAssertTrue(session.liveStore.isManuallyClosed(running.endpointKey))
    XCTAssertNil(session.runtimes[running.id])
    XCTAssertFalse(session.liveStore.retainedRuntimeIds.contains(running.id))
    XCTAssertTrue(runningRuntime.isInvalidated)
    XCTAssertNil(session.activeLiveEntry)
    XCTAssertNotNil(session.liveStore.entry(id: running.id, in: wsId))

    // 停止済み削除は一覧除去・ランタイム 2 段階解放・選択解除し、手動閉鎖集合は変えない。
    XCTAssertNotNil(session.selectLiveEntry(toStop.id))
    let stoppedRuntime = try XCTUnwrap(
      session.ensureRuntime(for: try XCTUnwrap(session.activeTarget)))
    monitor.emit([try makeLiveServer(port: runningPort)])
    XCTAssertNotNil(session.selectLiveEntry(toStop.id))
    XCTAssertNotNil(session.removeStoppedLiveEntry(toStop.id))
    XCTAssertFalse(session.liveStore.isManuallyClosed(toStop.endpointKey))
    XCTAssertNil(session.runtimes[toStop.id])
    XCTAssertFalse(session.liveStore.retainedRuntimeIds.contains(toStop.id))
    XCTAssertTrue(stoppedRuntime.isInvalidated)
    XCTAssertNil(session.liveStore.entry(id: toStop.id, in: wsId))

    // プロファイル変更でローカルスペースの LIVE ランタイムが 2 段階解放される。
    let otherProfile = try XCTUnwrap(
      session.store.profiles.first { $0.id != localSpace.profileId })
    XCTAssertNotNil(session.selectLiveEntry(running.id))
    let beforeProfile = try XCTUnwrap(
      session.ensureRuntime(for: try XCTUnwrap(session.activeTarget)))
    XCTAssertTrue(session.liveStore.retainedRuntimeIds.contains(running.id))
    XCTAssertTrue(session.setSpaceProfile(localSpace.id, profileId: otherProfile.id))
    XCTAssertNil(session.runtimes[running.id])
    XCTAssertFalse(session.liveStore.retainedRuntimeIds.contains(running.id))
    XCTAssertTrue(beforeProfile.isInvalidated)

    // removeLocalSpace で liveStore と watchedRoots・ランタイムがすべて片づく。
    let beforeRemove = try XCTUnwrap(
      session.ensureRuntime(for: try XCTUnwrap(session.activeTarget)))
    session.removeLocalSpace(for: wsId)
    XCTAssertTrue(session.liveStore.entries(for: wsId).isEmpty)
    XCTAssertNil(session.runtimes[running.id])
    XCTAssertTrue(session.liveStore.retainedRuntimeIds.isEmpty)
    XCTAssertTrue(beforeRemove.isInvalidated)
    XCTAssertEqual(monitor.watchedRootsHistory.last, [])
  }

  func testLayerViewCommandWPinDisabledAndContextMenuItems() throws {
    let ports = try LocalLoopbackHTTPServer.reserveClosedPorts(3)
    let (stopPort, runPort, bgPort) = (ports[0], ports[1], ports[2])
    let fx = makeLiveSession()
    let (session, monitor, wsId) = (fx.session, fx.monitor, fx.workspaceId)
    let localSpace = try XCTUnwrap(session.store.currentLocalSpace)
    let bgURL = try XCTUnwrap(URL(string: "http://127.0.0.1:\(bgPort)/bg"))
    let bgToday = try XCTUnwrap(
      session.openTab(in: localSpace.id, section: .today, url: bgURL, activate: true))

    let browser = makeHostedLayer(session: session).browser
    browser.setMode(.full, animated: false)

    monitor.emit([try makeLiveServer(port: stopPort), try makeLiveServer(port: runPort)])
    let eStop = try XCTUnwrap(session.liveStore.entries(for: wsId).first { $0.port == stopPort })
    let eRun = try XCTUnwrap(session.liveStore.entries(for: wsId).first { $0.port == runPort })
    XCTAssertNotNil(session.selectLiveEntry(eRun.id))

    // LIVE 表示中は裏に URL 付き .today タブがあってもピン留め無効・裏タブ不変。
    browser.toggleActiveTabPin()
    XCTAssertEqual(session.activeLiveEntry?.id, eRun.id)
    XCTAssertEqual(session.store.tab(id: bgToday.id)?.section, .today, "裏の TODAY タブをピン留めしない")

    // 稼働中 LIVE への ⌘W は閉鎖（一覧残置＋手動閉鎖記録）し、裏の TODAY タブを閉じない。
    browser.closeActiveTodayTab()
    XCTAssertTrue(session.liveStore.isManuallyClosed(eRun.endpointKey))
    XCTAssertNotNil(session.liveStore.entry(id: eRun.id, in: wsId))
    XCTAssertNotNil(session.store.tab(id: bgToday.id))
    XCTAssertTrue(session.store.closedTabs.isEmpty)

    // 停止中 LIVE（保持中ランタイムあり）への ⌘W は一覧削除（手動閉鎖非記録）し、裏タブを閉じない。
    XCTAssertNotNil(session.selectLiveEntry(eStop.id))
    monitor.emit([try makeLiveServer(port: runPort)])
    XCTAssertNotNil(session.selectLiveEntry(eStop.id))
    browser.closeActiveTodayTab()
    XCTAssertFalse(session.liveStore.isManuallyClosed(eStop.endpointKey))
    XCTAssertNil(session.liveStore.entry(id: eStop.id, in: wsId))
    XCTAssertNotNil(session.store.tab(id: bgToday.id))
    XCTAssertTrue(session.store.closedTabs.isEmpty)

    // コンテキストメニュー項目構成（未生成停止カードは「開く」を省く）。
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
