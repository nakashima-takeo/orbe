import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

final class WindowControllerRestoreTests: OrbeTestCase {

  private let stampBackground = Date(timeIntervalSinceReferenceDate: 700_000_000)
  private let stampFront = Date(timeIntervalSinceReferenceDate: 800_000_000)

  override func setUp() {
    super.setUp()
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
  }

  private func state(_ name: String, activeTab: Int, tabs count: Int) -> WorkspaceState {
    WorkspaceState(
      name: name, rootPath: "/tmp", activeTab: activeTab,
      tabs: (0..<count).map {
        TabState(cwd: "/tmp", agent: nil, explicitTitle: "t\($0)")
      })
  }

  private func overrideLayer() -> SettingsLayer {
    var layer = SettingsLayer()
    layer[SettingKeys.fontSize] = 18
    layer[SettingKeys.theme] = .dark
    layer[SettingKeys.defaultAgent] = "codex"
    return layer
  }

  private func homeWorkspace() -> WorkspaceState {
    WorkspaceState(
      name: "Home", rootPath: HomeFolder.url.path, activeTab: 0,
      tabs: [.terminal(cwd: "/work/home", explicitTitle: "home", id: TestTabIds.next())],
      groups: [
        GroupState(
          root: GitWorktreeRoot.root(of: HomeFolder.url.path),
          editor: EditorState(documents: .init(open: ["/work/notes.md"], active: "/work/notes.md")))
      ])
  }

  private func launch(
    activeWorkspace: Int, _ workspaces: [WorkspaceState], windowSize: WindowSize? = nil,
    terminals: any TabTerminals = TabTerminalsFactory.make()
  ) -> WindowController {
    WorkspacePersistence.save(
      WorkspacesFile(
        version: WorkspacePersistence.version, activeWorkspace: activeWorkspace,
        workspaces: workspaces, windowSize: windowSize))
    return WindowController(terminals: terminals)
  }

  func testRoundTripForEmptyActiveWorkspaceAdvancesOnlyLastUsedAt() throws {
    let home = homeWorkspace()
    let original = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(
          name: "dormant", rootPath: "/tmp/dormant", activeTab: 0, tabs: [],
          lastUsedAt: stampBackground),
        WorkspaceState(
          name: "loaded", rootPath: "/tmp/loaded", activeTab: 1,
          tabs: [
            .terminal(cwd: "/work/api", explicitTitle: "api", id: TestTabIds.next()),
            .terminal(
              cwd: "/work/web",
              agent: AgentSession(command: "claude", sessionId: "web-1"), id: TestTabIds.next()),
            .terminal(cwd: "/work/docs", id: TestTabIds.next()),
          ],
          lastUsedAt: stampFront, settingsOverride: overrideLayer(),
          lastWorktreeBase: "origin/release/0.8"),
        home,
      ],
      windowSize: WindowSize(width: 700, height: 400), homeWorkspaceId: home.id,
      homeSelected: true)
    WorkspacePersistence.save(original)

    let before = Date()
    let wc = WindowController()
    XCTAssertTrue(wc.current.tabs.isEmpty)
    XCTAssertFalse(wc.current.activated, "0 タブは前面表示中でも materialize 済みではない")
    wc.session.flushSave()

    let saved = try XCTUnwrap(WorkspacePersistence.load())
    let stamp = try XCTUnwrap(saved.workspaces[0].lastUsedAt)
    XCTAssertGreaterThanOrEqual(stamp, before, "0 タブでも workspace の前面利用は MRU を進める")
    var expected = original
    expected.workspaces[0].lastUsedAt = stamp
    XCTAssertEqual(saved, expected, "起床状態は永続化せず、進むのは前面利用の lastUsedAt だけ")
  }

  func testRoundTripWithMountedTabOnlyAdvancesActiveLastUsedAt() throws {
    let userHome = FileManager.default.homeDirectoryForCurrentUser.path
    let home = homeWorkspace()
    let original = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 1,
      workspaces: [
        WorkspaceState(
          name: "background", rootPath: "/tmp/bg", activeTab: 0,
          tabs: [.terminal(cwd: "/work/bg", explicitTitle: "bg", id: TestTabIds.next())],
          lastUsedAt: stampBackground),
        WorkspaceState(
          name: "front", rootPath: userHome, activeTab: 0,
          tabs: [
            .terminal(cwd: userHome, explicitTitle: "front", id: TestTabIds.next())
          ],
          lastUsedAt: stampFront, settingsOverride: overrideLayer()),
        home,
      ],
      windowSize: WindowSize(width: 700, height: 400), homeWorkspaceId: home.id)
    WorkspacePersistence.save(original)
    let before = Date()

    let wc = WindowController()
    wc.session.flushSave()

    let saved = try XCTUnwrap(WorkspacePersistence.load())
    let stamp = try XCTUnwrap(saved.workspaces[1].lastUsedAt, "アクティブ workspace には刻印が残る")
    XCTAssertGreaterThanOrEqual(stamp, before, "アクティブ化でアクティブ workspace の lastUsedAt が now へ進む")

    var expected = original
    expected.workspaces[1].lastUsedAt = stamp
    XCTAssertEqual(saved, expected, "進むのは lastUsedAt だけ——mount してもモデルは他に 1 つも動かない")
  }

  func testLaunchFromLegacyV2FileRewritesToCurrentVersion() throws {
    try Data(
      """
      {"version":2,"activeWorkspace":0,"workspaces":[\
      {"name":"default","rootPath":"/","activeTab":0,"tabs":[{"leaf":{"cwd":"/r/a"}}]}]}
      """.utf8
    ).write(to: try workspacesFile())

    let wc = WindowController()
    wc.session.flushSave()

    let saved = try XCTUnwrap(WorkspacePersistence.load())
    XCTAssertEqual(saved.version, WorkspacePersistence.version, "起動 1 回で現行バージョンへ書き直す")
    XCTAssertEqual(saved.workspaces[0].tabs.map(\.cwd), ["/r/a"], "v2 のタブ構成を失わない")
    XCTAssertEqual(wc.current.tabs.count, 1)
  }

  func testDuplicatedIdsAreSeparatedOnRestore() throws {
    let shared = UUID()
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: ["first", "second"].map {
        WorkspaceState(name: $0, rootPath: "/tmp", activeTab: 0, tabs: [], id: shared)
      })
    try JSONEncoder().encode(file).write(to: workspacesFile())

    let wc = WindowController()
    let first = try XCTUnwrap(wc.workspaces.first { $0.name == "first" })
    let second = try XCTUnwrap(wc.workspaces.first { $0.name == "second" })

    XCTAssertEqual(first.id, shared, "先の方が元の ID を保つ")
    XCTAssertNotEqual(second.id, shared)
    XCTAssertNotNil(wc.session.controlActivateWorkspace(workspaceId: second.id))
    XCTAssertTrue(wc.current === second, "後ろの workspace も ID で指せる")
  }

  func testActiveWorkspaceIndexClampsToLast() {
    let wc = launch(
      activeWorkspace: 7, [state("a", activeTab: 0, tabs: 0), state("b", activeTab: 0, tabs: 0)])
    XCTAssertEqual(wc.activeWorkspace, 1, "範囲超の activeWorkspace は最終 index へ丸める")
    XCTAssertEqual(wc.window.title, "b", "丸めた先の workspace が実際にアクティブになる")
  }

  func testNegativeActiveWorkspaceIndexClampsToZero() {
    let wc = launch(
      activeWorkspace: -3, [state("a", activeTab: 0, tabs: 0), state("b", activeTab: 0, tabs: 0)])
    XCTAssertEqual(wc.activeWorkspace, 0, "負値の activeWorkspace は 0 へ丸める")
    XCTAssertEqual(wc.window.title, "a", "丸めた先の workspace が実際にアクティブになる")
  }

  func testActiveTabIndexClampsWithinEachWorkspace() {
    let wc = launch(
      activeWorkspace: 0,
      [
        state("dormant", activeTab: 5, tabs: 0),
        state("over", activeTab: 9, tabs: 2),
        state("under", activeTab: -4, tabs: 2),
      ])
    XCTAssertEqual(wc.store.screen.selection(of: wc.workspaces[0]), .empty, "0 タブ workspace は空")
    XCTAssertEqual(
      wc.store.screen.selectedTabIndex(in: wc.workspaces[1]), 1, "範囲超の activeTab は最終タブへ丸める")
    XCTAssertEqual(
      wc.store.screen.selectedTabIndex(in: wc.workspaces[2]), 0, "負値の activeTab は 0 へ丸める")
  }

  func testOversizedWindowSizeIsRememberedUnclamped() throws {
    let huge = WindowSize(width: 99_999, height: 99_999)
    let wc = launch(activeWorkspace: 0, [state("dormant", activeTab: 0, tabs: 0)], windowSize: huge)

    wc.session.flushSave()

    XCTAssertEqual(
      WorkspacePersistence.load()?.windowSize, huge, "記憶はユーザー意図サイズのまま（表示クランプで削られない）")
  }

  func testRestoredWindowFitsVisibleFrame() throws {
    let wc = launch(
      activeWorkspace: 0, [state("dormant", activeTab: 0, tabs: 0)],
      windowSize: WindowSize(width: 99_999, height: 99_999))

    guard let visible = (wc.window.screen ?? NSScreen.main)?.visibleFrame.size else {
      throw XCTSkip("画面を持たない環境では表示クランプ自体が起きない（記憶側は別テストが無条件に見る）")
    }
    XCTAssertLessThanOrEqual(wc.window.frame.width, visible.width, "復元幅は画面の可視領域に収まる")
    XCTAssertLessThanOrEqual(wc.window.frame.height, visible.height, "復元高さは画面の可視領域に収まる")
  }

  func testATerminalStartsAtTheRestoredSizeBeforeTheWindowIsShown() throws {
    let terminals = TabTerminalsFake()
    let wc = launch(
      activeWorkspace: 0, [state("work", activeTab: 0, tabs: 1)],
      windowSize: WindowSize(width: 700, height: 400), terminals: terminals)
    pumpMain(until: { terminals.made.first?.isInWindow == true }, "前提: タブの画面がウィンドウに載っている")
    let surface = try XCTUnwrap(terminals.made.first?.view)
    let started = surface.frame.size

    wc.window.contentView?.layoutSubtreeIfNeeded()

    XCTAssertEqual(started, surface.frame.size, "最初に画面を開いたときに、端末の大きさが変わる")
  }

  @MainActor func testScheduleSaveWritesOnlyAfterDebounce() throws {
    let wc = launch(activeWorkspace: 0, [state("dormant", activeTab: 0, tabs: 0)])
    wc.session.flushSave()
    var deadline: (@MainActor () -> Void)?
    wc.session.saveDelay.schedule = { _, fire in deadline = fire }
    let saved = try workspacesFile()
    try FileManager.default.removeItem(at: saved)

    wc.session.scheduleSave()
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: saved.path), "予約した直後は書かない（変化をまとめる）")

    try XCTUnwrap(deadline, "保存が予約されていない")()
    XCTAssertTrue(FileManager.default.fileExists(atPath: saved.path), "締切を過ぎたら書く")
  }

  @MainActor func testSelectingAnotherTabInTheSameWorkspaceIsSaved() throws {
    let wc = launch(
      activeWorkspace: 0, [state("work", activeTab: 0, tabs: 2)], terminals: TabTerminalsFake())
    wc.session.flushSave()
    var deadline: (@MainActor () -> Void)?
    wc.session.saveDelay.schedule = { _, fire in deadline = fire }

    wc.session.select(0)
    XCTAssertNil(deadline, "選択が変わらないのに保存を予約している")

    wc.session.select(1)
    try XCTUnwrap(deadline, "選択が変わったのに保存が予約されていない")()
    XCTAssertEqual(try XCTUnwrap(WorkspacePersistence.load()).workspaces[0].activeTab, 1)
  }

  @MainActor func testFlushSaveCancelsPendingDebounce() throws {
    let wc = launch(activeWorkspace: 0, [state("dormant", activeTab: 0, tabs: 0)])
    var deadline: (@MainActor () -> Void)?
    wc.session.saveDelay.schedule = { _, fire in deadline = fire }
    wc.session.scheduleSave()
    wc.session.flushSave()
    let saved = try workspacesFile()
    try FileManager.default.removeItem(at: saved)

    try XCTUnwrap(deadline, "保存が予約されていない")()
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: saved.path), "flushSave 後に取り残された予約は書かない")
  }
}
