import XCTest

@testable import Orbe

final class SessionStoreTabGroupTests: OrbeTestCase {

  func tab(_ key: String) -> WorkspaceTab {
    let tab = WorkspaceTab(
      id: TestTabIds.next(), cwd: "/tmp", group: TabGroup(key: key), terminal: SurfaceTerminal())
    tab.explicitTitle = key
    return tab
  }

  func workspace(_ keys: [String], active: Int = 0) -> Workspace {
    let ws = Workspace(name: "ws", rootPath: "/tmp")
    ws.tabs = keys.map(tab)
    ws.selection = .tab(ws.tabs[active])
    return ws
  }

  func makeStore(_ keys: [String], active: Int = 0) -> SessionStore {
    SessionStore(workspaces: [workspace(keys, active: active)], activeWorkspace: 0)
  }

  func keys(_ ws: Workspace) -> [String] { ws.tabs.map(\.groupKey) }

  func activeTab(_ ws: Workspace) -> WorkspaceTab { ws.selectedTab! }

  func testSegmentsSplitAtKeyBoundaries() {
    let tabs = ["a", "a", "b", "a", "c", "c", "c"].map(tab)
    XCTAssertEqual(
      SessionStore.segments(of: tabs), [0..<2, 2..<3, 3..<4, 4..<7],
      "連は隣接する同キーだけ。離れた同キーは別の連")
    XCTAssertEqual(SessionStore.segments(of: []), [], "0 タブは連なし")
  }

  func testLoadGroupsNonAdjacentTabsStablyAndKeepsActiveTab() {
    let ws = workspace(["a", "b", "a", "c", "b"], active: 2)
    let viewed = activeTab(ws)
    let store = SessionStore(workspaces: [], activeWorkspace: 0)

    store.load(workspaces: [ws], activeWorkspace: 0)

    XCTAssertEqual(keys(ws), ["a", "a", "b", "b", "c"], "初出順で連へ寄せる（安定分割）")
    XCTAssertTrue(activeTab(ws) === viewed, "active は正規化前と同じタブを指す")
    XCTAssertEqual(ws.selectedTabIndex, 1, "そのタブの新しい index")
  }

  func testLoadLeavesAlreadyGroupedOrderUntouched() {
    let ws = workspace(["b", "b", "a", "c"])
    let before = ws.tabs
    let store = SessionStore(workspaces: [], activeWorkspace: 0)

    store.load(workspaces: [ws], activeWorkspace: 0)

    XCTAssertTrue(ws.tabs.elementsEqual(before, by: ===), "隣接済みならそのまま")
  }

  func testInsertTabLandsAtRightEndOfItsSegment() {
    let store = makeStore(["a", "a", "b"])
    let new = tab("a")

    XCTAssertEqual(store.insertTab(new, intoWorkspaceAt: 0), 2, "a の連の右端 = index 2")
    XCTAssertEqual(keys(store.current), ["a", "a", "a", "b"])
    XCTAssertTrue(store.current.tabs[2] === new)
  }

  func testInsertTabIntoActiveWorkspaceKeepsActiveOnSameTab() {
    let store = makeStore(["a", "b", "b"], active: 1)
    let viewed = activeTab(store.current)

    _ = store.insertTab(tab("a"), intoWorkspaceAt: 0)

    XCTAssertTrue(activeTab(store.current) === viewed, "active は挿入前と同じタブ")
    XCTAssertEqual(store.current.selectedTabIndex, 2, "index は 1 つ繰り下がる")
  }

  func testInsertTabIntoBackgroundWorkspaceActivatesInsertedTab() {
    let background = workspace(["a", "b"], active: 0)
    let store = SessionStore(
      workspaces: [workspace(["x"]), background], activeWorkspace: 0)
    let new = tab("a")

    XCTAssertEqual(store.insertTab(new, intoWorkspaceAt: 1), 1, "a の連の右端")
    XCTAssertTrue(activeTab(background) === new, "背景 workspace の active は挿したタブ")
  }

  func testRestoredTabJoinsItsSegmentWithoutMovingSelection() {
    let store = makeStore(["a", "b", "b"], active: 1)
    let before = activeTab(store.current)

    XCTAssertEqual(store.insertTabUnselected(tab("a"), intoWorkspaceAt: 0), 1, "a の連の右端")
    XCTAssertEqual(keys(store.current), ["a", "a", "b", "b"])
    XCTAssertTrue(activeTab(store.current) === before, "選択は同じタブのまま（index は 2 へ）")

    let background = workspace(["a", "b"], active: 0)
    let two = SessionStore(workspaces: [workspace(["x"]), background], activeWorkspace: 0)
    XCTAssertEqual(two.insertTabUnselected(tab("z"), intoWorkspaceAt: 1), 2, "同キーが無ければ末尾")
    XCTAssertEqual(background.selectedTabIndex, 0, "背景 workspace の active は動かない")
  }
}
