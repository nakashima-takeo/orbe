import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `WindowController` の LIVE 配線（ターゲット同期・`workspace.groups` 収集と `flushChrome()` 連動・
/// 汎用ルート除外・非アクティブ `setWorkspaceDir`・可視性連動・自動オープン 5 条件・非奪焦点右シート展開・
/// 手動閉鎖記憶と自動閉鎖非記録）を検証する。
extension WindowControllerBrowserTests {
  @MainActor
  private final class ControllableLiveMonitor: BrowserLiveMonitoring {
    var onSnapshot: ((BrowserLiveObservedSnapshot) -> Void)?
    private(set) var started = false
    private(set) var stopped = false
    private(set) var watchedRoots: Set<String> = []
    private(set) var visibilityHistory: [BrowserLiveVisibility] = []

    func start() { started = true }
    func stop() { stopped = true }
    func updateWatchedRoots(_ roots: Set<String>) { watchedRoots = roots }
    func updateVisibility(_ visibility: BrowserLiveVisibility) {
      visibilityHistory.append(visibility)
    }

    func emit(_ servers: [BrowserLiveObservedServer]) {
      onSnapshot?(BrowserLiveObservedSnapshot(running: servers))
    }
  }

  private func liveServer(
    root: String, host: String = "localhost", port: UInt16, isBaseline: Bool = false
  ) throws -> BrowserLiveObservedServer {
    let url = try XCTUnwrap(BrowserLivePortFilter.serverURL(displayHost: host, port: port))
    return BrowserLiveObservedServer(
      key: BrowserLiveObservedKey(
        worktreeRoot: root, baseHost: BrowserLivePortFilter.baseHost(for: host), port: port),
      displayHost: host,
      identity: BrowserLiveProcessIdentity(pid: pid_t(port), startSec: 1, startUsec: 0),
      url: url,
      isBaseline: isBaseline)
  }

  private func makeLiveWorkspaceDir(_ name: String) throws -> (raw: String, canonical: String) {
    let dir = TestScratch.caseDir.appendingPathComponent(name, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return (dir.path, GitWorktreeRoot.root(of: dir.path))
  }

  @MainActor
  func testLiveTargetsSyncWorktreeTabsFlushChromeGenericExclusionsAndVisibility() throws {
    let monitor = ControllableLiveMonitor()
    BrowserLiveMonitorFactory.makeOverride = { monitor }
    let dirA = try makeLiveWorkspaceDir("ws-a")
    let dirWorktree = try makeLiveWorkspaceDir("ws-a-wt")
    let dirB = try makeLiveWorkspaceDir("ws-b")
    let dirB2 = try makeLiveWorkspaceDir("ws-b2")
    let homePath = FileManager.default.homeDirectoryForCurrentUser.path
    let canonicalHome = GitWorktreeRoot.normalizedPath(homePath)

    let window = OrbeWindowFake()
    let wc = try restore(
      [
        WorkspaceState(
          name: "alpha", rootPath: dirA.raw, activeTab: 0,
          tabs: [TabState(cwd: dirA.raw, agent: nil, explicitTitle: nil)]),
        WorkspaceState(name: "beta", rootPath: dirB.raw, activeTab: 0, tabs: []),
        WorkspaceState(
          name: "home", rootPath: homePath, activeTab: 0,
          tabs: [TabState(cwd: "/", agent: nil, explicitTitle: nil)]),
      ], window: window)

    XCTAssertTrue(monitor.started)
    XCTAssertTrue(monitor.watchedRoots.contains(dirA.canonical))
    XCTAssertTrue(monitor.watchedRoots.contains(dirB.canonical))
    XCTAssertFalse(monitor.watchedRoots.contains(canonicalHome), "ホームディレクトリ自体は監視対象から除外")
    XCTAssertFalse(monitor.watchedRoots.contains("/"), "ルートディレクトリ / は監視対象から除外")
    XCTAssertEqual(monitor.visibilityHistory.last, .hidden, "未表示・非キー起動時は hidden")

    // workspace.rootPath と別ディレクトリのタブを openTab / closeTab し、flushChrome() 経由で追従する。
    let opened = try XCTUnwrap(wc.openTab(workspaceIndex: 0, cwd: dirWorktree.raw))
    nextTurn()
    XCTAssertTrue(monitor.watchedRoots.contains(dirWorktree.canonical))
    let worktreeTab = try XCTUnwrap(wc.workspaces[0].tabs.first { $0.id == opened.tabId })
    wc.closeTab(worktreeTab, origin: .gesture)
    nextTurn()
    XCTAssertFalse(monitor.watchedRoots.contains(dirWorktree.canonical))

    // 非アクティブ workspace の rootPath 変更も即時同期される。
    let betaIndex = try XCTUnwrap(wc.workspaces.firstIndex { $0.name == "beta" })
    XCTAssertNotEqual(betaIndex, wc.activeWorkspace)
    wc.setWorkspaceDir(betaIndex, to: dirB2.raw)
    XCTAssertTrue(monitor.watchedRoots.contains(dirB2.canonical))
    XCTAssertFalse(monitor.watchedRoots.contains(dirB.canonical))

    window.isKey = true
    XCTAssertEqual(monitor.visibilityHistory.last, .foreground)
    window.isKey = false
    XCTAssertEqual(monitor.visibilityHistory.last, .hidden)

    wc.stopBrowserSession()
    XCTAssertTrue(monitor.stopped)
  }

  @MainActor
  func testLiveAutoOpenKeepsTerminalFocusAndDimensionAndHonorsAllFiveGuards() throws {
    let ports = try LocalLoopbackHTTPServer.reserveClosedPorts(7)
    let monitor = ControllableLiveMonitor()
    BrowserLiveMonitorFactory.makeOverride = { monitor }
    let dirA = try makeLiveWorkspaceDir("auto-a")
    let dirB = try makeLiveWorkspaceDir("auto-b")

    let window = OrbeWindowFake()
    let wc = try restore(
      [
        WorkspaceState(
          name: "alpha", rootPath: dirA.raw, activeTab: 0,
          tabs: [TabState(cwd: dirA.raw, agent: nil, explicitTitle: nil)]),
        WorkspaceState(name: "beta", rootPath: dirB.raw, activeTab: 0, tabs: []),
      ], window: window)
    window.isKey = true
    layout(wc)
    let tab = try XCTUnwrap(wc.activeTab)
    let terminalSize = tab.surface.bounds.size
    window.makeFirstResponder(tab.surface)

    try assertLiveAutoOpenGuardsBlockWhenUnmet(
      wc: wc, window: window, monitor: monitor,
      roots: (active: dirA.canonical, inactive: dirB.canonical), ports: Array(ports[0..<5]))

    // 全 5 条件成立: 端末焦点・端末寸法を壊さず非焦点の右シートで自動オープンする。
    monitor.emit([
      try liveServer(root: dirA.canonical, port: ports[0], isBaseline: true),
      try liveServer(root: dirA.canonical, port: ports[5]),
    ])
    XCTAssertEqual(wc.browserMode, .sheet)
    XCTAssertEqual(wc.browserSession.activeLiveEntry?.port, ports[5])
    XCTAssertTrue(window.firstResponder === tab.surface, "自動オープンで端末から焦点を奪わない")
    XCTAssertFalse(wc.browserWasFocused)
    XCTAssertFalse(wc.browserView.isBrowserFocused)
    layout(wc)
    XCTAssertEqual(tab.surface.bounds.size, terminalSize, "端末寸法を 1px も変えない")

    // 条件①: ブラウザ既開中（自由スペース閲覧中）は割り込まない。
    let freeSpace = try XCTUnwrap(wc.browserSession.store.freeSpaces.first)
    XCTAssertTrue(wc.browserSession.selectSpace(.free(freeSpace.id)))
    monitor.emit([
      try liveServer(root: dirA.canonical, port: ports[0], isBaseline: true),
      try liveServer(root: dirA.canonical, port: ports[5]),
      try liveServer(root: dirA.canonical, port: ports[6]),
    ])
    XCTAssertEqual(wc.browserSession.store.activeSpaceSelection, .free(freeSpace.id))
  }

  @MainActor
  private func assertLiveAutoOpenGuardsBlockWhenUnmet(
    wc: WindowController,
    window: OrbeWindowFake,
    monitor: ControllableLiveMonitor,
    roots: (active: String, inactive: String),
    ports: [UInt16]
  ) throws {
    let (dirA, dirB) = (roots.active, roots.inactive)
    let baseline = try liveServer(root: dirA, port: ports[0], isBaseline: true)
    monitor.emit([baseline])
    XCTAssertEqual(wc.browserMode, .closed)
    XCTAssertEqual(wc.browserSession.liveStore.runningCount(for: wc.current.id), 1)

    // 条件②: 非アクティブ workspace の新規サーバーでは自動オープンしない。
    monitor.emit([baseline, try liveServer(root: dirB, port: ports[1])])
    XCTAssertEqual(wc.browserMode, .closed)

    // 条件③: 設定 OFF（workspace 上書き）では自動オープンしない。
    var overrideLayer = SettingsLayer()
    overrideLayer[SettingKeys.browserLiveAutoOpen] = false
    wc.current.settingsOverride = overrideLayer
    monitor.emit([baseline, try liveServer(root: dirA, port: ports[2])])
    XCTAssertEqual(wc.browserMode, .closed)
    wc.current.settingsOverride = nil

    // 条件④: 非キー窓では自動オープンしない。
    window.isKey = false
    monitor.emit([baseline, try liveServer(root: dirA, port: ports[3])])
    XCTAssertEqual(wc.browserMode, .closed)
    window.isKey = true

    // 条件⑤: localhost が外部自動転送ルール登録済みなら自動オープンしない。
    XCTAssertTrue(wc.browserSession.setExternalHandoffHost("localhost", enabled: true))
    monitor.emit([baseline, try liveServer(root: dirA, port: ports[4])])
    XCTAssertEqual(wc.browserMode, .closed)
    XCTAssertTrue(wc.browserSession.setExternalHandoffHost("localhost", enabled: false))
  }

  @MainActor
  func testManualBrowserCloseRecordsLivePortWhileYieldAndStopDoNot() throws {
    let port = try LocalLoopbackHTTPServer.reserveClosedPort()
    let monitor = ControllableLiveMonitor()
    BrowserLiveMonitorFactory.makeOverride = { monitor }
    let dir = try makeLiveWorkspaceDir("manual-close")
    let window = OrbeWindowFake()
    let wc = try restore(
      [
        WorkspaceState(
          name: "alpha", rootPath: dir.raw, activeTab: 0,
          tabs: [TabState(cwd: dir.raw, agent: nil, explicitTitle: nil)])
      ], window: window)
    window.isKey = true

    monitor.emit([try liveServer(root: dir.canonical, port: port)])
    XCTAssertEqual(wc.browserMode, .sheet)
    let entry = try XCTUnwrap(wc.browserSession.activeLiveEntry)

    // 全面ブラウザから下層へ譲る自動閉鎖（yieldBrowserToUnderlay）では手動閉鎖を記録しない。
    wc.setBrowserMode(.full, animated: false)
    wc.yieldBrowserToUnderlay(animated: false)
    XCTAssertEqual(wc.browserMode, .closed)
    XCTAssertFalse(wc.browserSession.liveStore.isManuallyClosed(entry.endpointKey))

    // 再オープン後、⌘B 手動閉鎖のみ記録する。
    wc.setBrowserMode(.sheet, animated: false)
    XCTAssertEqual(wc.browserSession.activeLiveEntry?.id, entry.id)
    wc.setBrowserMode(.closed, animated: false)
    XCTAssertTrue(wc.browserSession.liveStore.isManuallyClosed(entry.endpointKey))

    // 停止→再起動しても手動閉鎖済みポートは再自動オープンしない。
    monitor.emit([])
    monitor.emit([try liveServer(root: dir.canonical, port: port)])
    XCTAssertEqual(wc.browserMode, .closed)
  }

  /// 前面オーバーレイ表示中・エディター `⌥` めくり中・リテラル IP 外部転送登録時は自動オープンを抑止し、
  /// 設定の global OFF と workspace 上書き ON のライブ適用へ追従する。
  @MainActor
  func testLiveAutoOpenBlockedByOverlayOptionHoldPeekAndLiteralIPHandoffAndSettingApply() throws {
    let ports = try LocalLoopbackHTTPServer.reserveClosedPorts(5)
    let monitor = ControllableLiveMonitor()
    BrowserLiveMonitorFactory.makeOverride = { monitor }
    let dir = try makeLiveWorkspaceDir("auto-guards-extra")
    let window = OrbeWindowFake()
    let wc = try restore(
      [
        WorkspaceState(
          name: "alpha", rootPath: dir.raw, activeTab: 0,
          tabs: [TabState(cwd: dir.raw, agent: nil, explicitTitle: nil)])
      ], window: window)
    let option = OptionHoldDriver(wc)
    let tab = try XCTUnwrap(wc.activeTab)
    window.isKey = true

    wc.showSettingsPalette()
    XCTAssertNotEqual(wc.model.overlay, .none)
    monitor.emit([try liveServer(root: dir.canonical, port: ports[0])])
    XCTAssertEqual(wc.browserMode, .closed, "前面オーバーレイ表示中は自動オープンしない")
    wc.dismissPalette()

    wc.toggleEditorFace()
    option.hold()
    XCTAssertTrue(wc.optionHold.isHolding)
    XCTAssertEqual(tab.group.view.mode, .peek, "前提: エディターをめくり中")
    monitor.emit([try liveServer(root: dir.canonical, port: ports[1])])
    XCTAssertEqual(wc.browserMode, .closed, "⌥ めくり中は自動オープンしない")
    XCTAssertTrue(wc.optionHold.isHolding, "自動オープン抑止により ⌥ めくりが中断されない")
    XCTAssertEqual(tab.group.view.mode, .peek)
    option.send([])

    XCTAssertTrue(wc.browserSession.setExternalHandoffHost("::1", enabled: true))
    monitor.emit([try liveServer(root: dir.canonical, host: "::1", port: ports[2])])
    XCTAssertEqual(wc.browserMode, .closed, "リテラル IPv6 外部転送登録時は自動オープンしない")
    XCTAssertTrue(wc.browserSession.setExternalHandoffHost("::1", enabled: false))

    wc.applySetting(SettingChange(SettingKeys.browserLiveAutoOpen, false), scope: .global)
    monitor.emit([try liveServer(root: dir.canonical, port: ports[3])])
    XCTAssertEqual(wc.browserMode, .closed, "global OFF 時は自動オープンしない")

    wc.applySetting(SettingChange(SettingKeys.browserLiveAutoOpen, true), scope: .workspace)
    monitor.emit([try liveServer(root: dir.canonical, port: ports[4])])
    XCTAssertEqual(wc.browserMode, .sheet, "workspace 上書き ON で自動オープンが有効になる")
    XCTAssertEqual(wc.browserSession.activeLiveEntry?.port, ports[4])
  }

  /// 停止済み LIVE 表示中の手動閉鎖および `stopBrowserSession()` では手動閉鎖ポートを記録しない。
  @MainActor
  func testManualBrowserCloseSkipsStoppedLiveAndStopSessionDoesNotRecord() throws {
    let port = try LocalLoopbackHTTPServer.reserveClosedPort()
    let monitor = ControllableLiveMonitor()
    BrowserLiveMonitorFactory.makeOverride = { monitor }
    let dir = try makeLiveWorkspaceDir("close-stopped")
    let window = OrbeWindowFake()
    let wc = try restore(
      [
        WorkspaceState(
          name: "alpha", rootPath: dir.raw, activeTab: 0,
          tabs: [TabState(cwd: dir.raw, agent: nil, explicitTitle: nil)])
      ], window: window)
    window.isKey = true

    monitor.emit([try liveServer(root: dir.canonical, port: port)])
    XCTAssertEqual(wc.browserMode, .sheet)
    let entry = try XCTUnwrap(wc.browserSession.activeLiveEntry)

    monitor.emit([])
    XCTAssertEqual(wc.browserSession.activeLiveEntry?.isRunning, false)
    wc.setBrowserMode(.closed, animated: false)
    XCTAssertFalse(
      wc.browserSession.liveStore.isManuallyClosed(entry.endpointKey),
      "停止済み LIVE 表示中の閉鎖では手動閉鎖記憶を付けない")

    monitor.emit([try liveServer(root: dir.canonical, port: port)])
    XCTAssertEqual(wc.browserMode, .sheet)
    wc.stopBrowserSession()
    XCTAssertFalse(wc.browserSession.liveStore.isManuallyClosed(entry.endpointKey))
  }

  /// ウィンドウ可視性（前面・背面可視・最小化／非可視）が delegate 通知経由で LIVE 監視器へ届く。
  @MainActor
  func testResolvedBrowserLiveVisibilityHandlesBackgroundVisibleAndMiniaturized() throws {
    let monitor = ControllableLiveMonitor()
    BrowserLiveMonitorFactory.makeOverride = { monitor }
    let dir = try makeLiveWorkspaceDir("visibility")
    let window = VisibilityWindowFake()
    window.fakeOcclusion = [.visible]
    let wc = try restore(
      [
        WorkspaceState(
          name: "alpha", rootPath: dir.raw, activeTab: 0,
          tabs: [TabState(cwd: dir.raw, agent: nil, explicitTitle: nil)])
      ], window: window)

    XCTAssertEqual(monitor.visibilityHistory.last, .backgroundVisible, "非キーかつ可視は backgroundVisible")

    window.fakeMiniaturized = true
    wc.windowDidMiniaturize(Notification(name: NSWindow.didMiniaturizeNotification, object: window))
    XCTAssertEqual(monitor.visibilityHistory.last, .hidden, "最小化中は hidden")

    window.fakeMiniaturized = false
    wc.windowDidDeminiaturize(
      Notification(name: NSWindow.didDeminiaturizeNotification, object: window))
    XCTAssertEqual(monitor.visibilityHistory.last, .backgroundVisible, "最小化解除で backgroundVisible")

    window.fakeOcclusion = []
    wc.windowDidChangeOcclusionState(
      Notification(name: NSWindow.didChangeOcclusionStateNotification, object: window))
    XCTAssertEqual(monitor.visibilityHistory.last, .hidden, "非可視で hidden")

    window.isKey = true
    XCTAssertEqual(monitor.visibilityHistory.last, .foreground, "キー取得で foreground")
  }
}

private final class VisibilityWindowFake: OrbeWindowFake {
  var fakeOcclusion: NSWindow.OcclusionState = []
  var fakeMiniaturized = false

  override var occlusionState: NSWindow.OcclusionState { fakeOcclusion }
  override var isMiniaturized: Bool { fakeMiniaturized }
}
