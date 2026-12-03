import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `WindowController` の LIVE 配線（ターゲット同期・非アクティブ `setWorkspaceDir`・可視性連動・
/// 自動オープン 5 条件・非奪焦点右シート展開・手動閉鎖記憶と自動閉鎖非記録）を検証する。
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
    func triggerScanNow() {}

    func emit(_ servers: [BrowserLiveObservedServer]) {
      onSnapshot?(BrowserLiveObservedSnapshot(running: servers))
    }
  }

  private func liveServer(root: String, port: UInt16, isBaseline: Bool = false) throws
    -> BrowserLiveObservedServer
  {
    let url = try XCTUnwrap(BrowserLivePortFilter.serverURL(displayHost: "localhost", port: port))
    return BrowserLiveObservedServer(
      key: BrowserLiveObservedKey(worktreeRoot: root, displayHost: "localhost", port: port),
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
  func testLiveTargetsSyncOnStartAndInactiveSetWorkspaceDirAndVisibilityUpdates() throws {
    let monitor = ControllableLiveMonitor()
    BrowserLiveMonitorFactory.makeOverride = { monitor }
    let dirA = try makeLiveWorkspaceDir("ws-a")
    let dirB = try makeLiveWorkspaceDir("ws-b")
    let dirB2 = try makeLiveWorkspaceDir("ws-b2")

    let window = OrbeWindowFake()
    let wc = try restore(
      [
        WorkspaceState(
          name: "alpha", rootPath: dirA.raw, activeTab: 0,
          tabs: [TabState(cwd: dirA.raw, agent: nil, explicitTitle: nil)]),
        WorkspaceState(name: "beta", rootPath: dirB.raw, activeTab: 0, tabs: []),
      ], window: window)

    XCTAssertTrue(monitor.started)
    XCTAssertTrue(monitor.watchedRoots.contains(dirA.canonical))
    XCTAssertTrue(monitor.watchedRoots.contains(dirB.canonical))
    XCTAssertEqual(monitor.visibilityHistory.last, .hidden, "未表示・非キー起動時は hidden")

    // 非アクティブ workspace の rootPath 変更も即時同期される。
    let betaIndex = try XCTUnwrap(wc.workspaces.firstIndex { $0.name == "beta" })
    XCTAssertNotEqual(betaIndex, wc.activeWorkspace)
    wc.setWorkspaceDir(betaIndex, to: dirB2.raw)
    XCTAssertTrue(monitor.watchedRoots.contains(dirB2.canonical))
    XCTAssertFalse(monitor.watchedRoots.contains(dirB.canonical))

    // キー取得で foreground、喪失で hidden（未表示窓）へ遷移する。
    window.isKey = true
    XCTAssertEqual(monitor.visibilityHistory.last, .foreground)
    window.isKey = false
    XCTAssertEqual(monitor.visibilityHistory.last, .hidden)

    wc.stopBrowserSession()
    XCTAssertTrue(monitor.stopped)
  }

  @MainActor
  func testLiveAutoOpenKeepsTerminalFocusAndDimensionAndHonorsAllFiveGuards() throws {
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
      wc: wc, window: window, monitor: monitor, dirA: dirA.canonical, dirB: dirB.canonical)

    // 全 5 条件成立: 端末焦点・端末寸法を壊さず非焦点の右シートで自動オープンする。
    monitor.emit([
      try liveServer(root: dirA.canonical, port: 5170, isBaseline: true),
      try liveServer(root: dirA.canonical, port: 5175),
    ])
    XCTAssertEqual(wc.browserMode, .sheet)
    XCTAssertEqual(wc.browserSession.activeLiveEntry?.port, 5175)
    XCTAssertTrue(window.firstResponder === tab.surface, "自動オープンで端末から焦点を奪わない")
    XCTAssertFalse(wc.browserWasFocused)
    XCTAssertFalse(wc.browserView.isBrowserFocused)
    layout(wc)
    XCTAssertEqual(tab.surface.bounds.size, terminalSize, "端末寸法を 1px も変えない")

    // 条件①: ブラウザ既開中（自由スペース閲覧中）は割り込まない。
    let freeSpace = try XCTUnwrap(wc.browserSession.store.freeSpaces.first)
    XCTAssertTrue(wc.browserSession.selectSpace(.free(freeSpace.id)))
    monitor.emit([
      try liveServer(root: dirA.canonical, port: 5170, isBaseline: true),
      try liveServer(root: dirA.canonical, port: 5175),
      try liveServer(root: dirA.canonical, port: 5176),
    ])
    XCTAssertEqual(wc.browserSession.store.activeSpaceSelection, .free(freeSpace.id))
  }

  @MainActor
  private func assertLiveAutoOpenGuardsBlockWhenUnmet(
    wc: WindowController,
    window: OrbeWindowFake,
    monitor: ControllableLiveMonitor,
    dirA: String,
    dirB: String
  ) throws {
    let baseline = try liveServer(root: dirA, port: 5170, isBaseline: true)
    monitor.emit([baseline])
    XCTAssertEqual(wc.browserMode, .closed)
    XCTAssertEqual(wc.browserSession.liveStore.runningCount(for: wc.current.id), 1)

    // 条件②: 非アクティブ workspace の新規サーバーでは自動オープンしない。
    monitor.emit([baseline, try liveServer(root: dirB, port: 5171)])
    XCTAssertEqual(wc.browserMode, .closed)

    // 条件③: 設定 OFF（workspace 上書き）では自動オープンしない。
    var overrideLayer = SettingsLayer()
    overrideLayer[SettingKeys.browserLiveAutoOpen] = false
    wc.current.settingsOverride = overrideLayer
    monitor.emit([baseline, try liveServer(root: dirA, port: 5172)])
    XCTAssertEqual(wc.browserMode, .closed)
    wc.current.settingsOverride = nil

    // 条件④: 非キー窓では自動オープンしない。
    window.isKey = false
    monitor.emit([baseline, try liveServer(root: dirA, port: 5173)])
    XCTAssertEqual(wc.browserMode, .closed)
    window.isKey = true

    // 条件⑤: localhost が外部自動転送ルール登録済みなら自動オープンしない。
    XCTAssertTrue(wc.browserSession.setExternalHandoffHost("localhost", enabled: true))
    monitor.emit([baseline, try liveServer(root: dirA, port: 5174)])
    XCTAssertEqual(wc.browserMode, .closed)
    XCTAssertTrue(wc.browserSession.setExternalHandoffHost("localhost", enabled: false))
  }

  @MainActor
  func testManualBrowserCloseRecordsLivePortWhileYieldAndStopDoNot() throws {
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

    monitor.emit([try liveServer(root: dir.canonical, port: 6001)])
    XCTAssertEqual(wc.browserMode, .sheet)
    let entry = try XCTUnwrap(wc.browserSession.activeLiveEntry)

    // 全面ブラウザから下層へ譲る自動閉鎖（yieldBrowserToUnderlay）では手動閉鎖を記録しない。
    wc.setBrowserMode(.full, animated: false)
    wc.yieldBrowserToUnderlay(animated: false)
    XCTAssertEqual(wc.browserMode, .closed)
    XCTAssertFalse(wc.browserSession.liveStore.isManuallyClosed(entry.endpointKey))

    // stopBrowserSession でも記録しない（再オープン後、⌘B 手動閉鎖のみ記録）。
    wc.setBrowserMode(.sheet, animated: false)
    XCTAssertEqual(wc.browserSession.activeLiveEntry?.id, entry.id)
    wc.setBrowserMode(.closed, animated: false)
    XCTAssertTrue(wc.browserSession.liveStore.isManuallyClosed(entry.endpointKey))

    // 停止→再起動しても手動閉鎖済みポートは再自動オープンしない。
    monitor.emit([])
    monitor.emit([try liveServer(root: dir.canonical, port: 6001)])
    XCTAssertEqual(wc.browserMode, .closed)
  }
}
