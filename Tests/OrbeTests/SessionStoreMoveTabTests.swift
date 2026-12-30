import XCTest

@testable import Orbe

final class SessionStoreMoveTabTests: OrbeTestCase {

  private func makeStore(tabCount n: Int, active: Int = 0) -> (SessionStore, [WorkspaceTab]) {
    let ws = Workspace(name: "ws", rootPath: "/tmp")
    let tabs = (0..<n).map { _ in WorkspaceTab.alone(cwd: "/tmp") }
    ws.tabs = tabs
    let store = SessionStore(
      workspaces: [ws], activeWorkspace: 0, selections: [ws.id: .tab(tabs[active])])
    return (store, tabs)
  }

  func testMoveBackwardReordersTabs() {
    let (store, t) = makeStore(tabCount: 4)
    XCTAssertTrue(store.moveTab(from: 3, to: 1), "実移動なので true")
    XCTAssertTrue(
      store.current.tabs.elementsEqual([t[0], t[3], t[1], t[2]], by: ===),
      "tab3 を挿入先 index1 へ → [0,3,1,2]")
  }

  func testMoveToEndReordersTabs() {
    let (store, t) = makeStore(tabCount: 4)
    XCTAssertTrue(store.moveTab(from: 0, to: 4), "to==count は範囲内 → true")
    XCTAssertTrue(
      store.current.tabs.elementsEqual([t[1], t[2], t[3], t[0]], by: ===),
      "tab0 を末尾へ → [1,2,3,0]")
    XCTAssertTrue(store.screen.selectedTab(in: store.current) === t[0], "選択は移動後の tab0 を指す")
    XCTAssertEqual(store.screen.selectedTabIndex(in: store.current), 3, "選択中の tab0 の新 index=3")
  }

  func testMovingOtherTabKeepsActiveOnSameController() {
    let (store, t) = makeStore(tabCount: 4, active: 1)
    XCTAssertTrue(store.moveTab(from: 0, to: 4))
    XCTAssertTrue(store.screen.selectedTab(in: store.current) === t[1], "active は依然 tab1 を指す")
    XCTAssertEqual(store.screen.selectedTabIndex(in: store.current), 0, "tab1 の index が 1→0 に追従")
  }

  func testDropOnItsOwnPositionIsNoOp() {
    let (store, t) = makeStore(tabCount: 4)
    XCTAssertFalse(store.moveTab(from: 1, to: 1), "同位置は false")
    XCTAssertFalse(store.moveTab(from: 1, to: 2), "自分の直後へのドロップは実移動なし → false")
    XCTAssertTrue(store.current.tabs.elementsEqual(t, by: ===), "配列は不変")
  }

  func testOutOfRangeIsRejected() {
    let (store, t) = makeStore(tabCount: 3)
    XCTAssertFalse(store.moveTab(from: 3, to: 0), "from==count は範囲外 → false")
    XCTAssertFalse(store.moveTab(from: -1, to: 0), "負の from → false")
    XCTAssertFalse(store.moveTab(from: 0, to: 4), "to>count は範囲外 → false")
    XCTAssertFalse(store.moveTab(from: 0, to: -1), "負の to → false")
    XCTAssertTrue(store.current.tabs.elementsEqual(t, by: ===), "配列は不変")
  }
}
