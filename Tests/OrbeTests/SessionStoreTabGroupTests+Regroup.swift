import XCTest

@testable import Orbe

extension SessionStoreTabGroupTests {

  func testRegroupMovesStrayTabToEndOfItsPeersSegment() {
    let store = makeStore(["a", "a", "a", "b", "b"])
    let moved = store.current.tabs[1]
    moved.group = TabGroup(key: "b")

    XCTAssertEqual(store.regroup(moved), 0, "動かしたので所属 workspace index")
    XCTAssertEqual(keys(store.current), ["a", "a", "b", "b", "b"], "b の連の右端へ")
    XCTAssertTrue(store.current.tabs[4] === moved)
  }

  func testRegroupEjectsSplittingTabToRightOfItsFormerSegment() {
    let store = makeStore(["a", "a", "a", "b"])
    let moved = store.current.tabs[1]
    moved.group = TabGroup(key: "z")

    XCTAssertEqual(store.regroup(moved), 0)
    XCTAssertEqual(keys(store.current), ["a", "a", "z", "b"], "元の連の直右")
  }

  func testRegroupLeavesTabAttachedToItsOwnSegmentInPlace() {
    let store = makeStore(["a", "a", "a", "b"])
    let tab = store.current.tabs[0]
    tab.group = TabGroup(key: "a")

    XCTAssertNil(store.regroup(tab), "隣接している＝不変条件は保たれている")
    XCTAssertTrue(store.current.tabs[0] === tab)
    XCTAssertEqual(keys(store.current), ["a", "a", "a", "b"])
  }

  func testRegroupLeavesTabInPlaceWhenItSplitsNoSegment() {
    let store = makeStore(["a", "a", "b"])
    let tab = store.current.tabs[1]
    tab.group = TabGroup(key: "z")

    XCTAssertNil(store.regroup(tab), "不変条件は破れていない＝動かさない")
    XCTAssertEqual(keys(store.current), ["a", "z", "b"])
  }

  func testRegroupKeepsTabsOnTheirOwnSide() {
    let store = makeStore(["d", "a", "a", "a", "job:a", "job:b", "job:b", "job:b"])
    let (left, right) = (store.current.tabs[2], store.current.tabs[6])
    left.group = TabGroup(key: "b")
    right.group = TabGroup(key: "d")

    store.regroup(left)
    store.regroup(right)

    XCTAssertEqual(
      keys(store.current), ["d", "a", "a", "b", "job:a", "job:b", "job:b", "job:d"])
  }

  func testRegroupKeepsActiveOnSameTabWhenAnotherTabMoves() {
    let store = makeStore(["a", "a", "a", "b"], active: 2)
    let viewed = activeTab(of: store)
    let moved = store.current.tabs[0]
    moved.group = TabGroup(key: "b")

    XCTAssertEqual(store.regroup(moved), 0)
    XCTAssertTrue(activeTab(of: store) === viewed, "index がずれても同じタブ")
    XCTAssertEqual(store.screen.selectedTabIndex(in: store.current), 1)
  }

  func testRegroupFollowsActiveTabWhenItMoves() {
    let store = makeStore(["a", "a", "a", "b"], active: 0)
    let moved = activeTab(of: store)
    moved.group = TabGroup(key: "b")

    XCTAssertEqual(store.regroup(moved), 0)
    XCTAssertTrue(activeTab(of: store) === moved, "移動後の自分")
    XCTAssertEqual(store.screen.selectedTabIndex(in: store.current), 3)
  }

  func testRegroupHandlesBackgroundWorkspaceAndReportsItsIndex() {
    let background = workspace(["a", "a", "a", "b"])
    let store = SessionStore(workspaces: [workspace(["x"]), background], activeWorkspace: 0)
    let moved = background.tabs[1]
    moved.group = TabGroup(key: "b")

    XCTAssertEqual(store.regroup(moved), 1, "背景 workspace の index")
    XCTAssertEqual(keys(background), ["a", "a", "b", "b"])
  }

  func testRegroupIgnoresUnknownTab() {
    let store = makeStore(["a", "b"])
    let before = store.current.tabs

    XCTAssertNil(store.regroup(tab("a")))
    XCTAssertTrue(store.current.tabs.elementsEqual(before, by: ===))
  }
}
