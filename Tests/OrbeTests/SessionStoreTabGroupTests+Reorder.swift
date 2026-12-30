import XCTest

@testable import Orbe

extension SessionStoreTabGroupTests {

  func testMoveTabRejectsDestinationOutsideItsSegment() {
    let store = makeStore(["a", "a", "b", "b", "job:b", "job:b"])
    let before = store.current.tabs

    XCTAssertFalse(store.moveTab(from: 0, to: 4), "a を b の連の後ろへ → false")
    XCTAssertFalse(store.moveTab(from: 3, to: 1), "b を a の連の中へ → false")
    XCTAssertFalse(store.moveTab(from: 3, to: 5), "b を同 worktree のジョブ側へ → false")
    XCTAssertFalse(store.moveTab(from: 4, to: 3), "job:b を同 worktree の通常側へ → false")
    XCTAssertTrue(store.current.tabs.elementsEqual(before, by: ===), "配列は不変")
  }

  func testMoveSegmentForwardKeepsInnerOrderAndActiveTab() {
    let store = makeStore(["a", "a", "b", "c", "c"], active: 1)
    let t = store.current.tabs

    XCTAssertTrue(store.moveSegment(containing: 0, to: 3), "a の連を b の後ろ（境界 3）へ")
    XCTAssertTrue(
      store.current.tabs.elementsEqual([t[2], t[0], t[1], t[3], t[4]], by: ===),
      "[b, a, a, c, c]")
    XCTAssertTrue(activeTab(of: store) === t[1], "active は動いた連の中の同じタブ")
    XCTAssertEqual(store.screen.selectedTabIndex(in: store.current), 2)
  }

  func testMoveSegmentBackwardMovesWholeRun() {
    let store = makeStore(["a", "b", "b", "b"], active: 0)
    let t = store.current.tabs

    XCTAssertTrue(store.moveSegment(containing: 2, to: 0), "b の連を先頭へ")
    XCTAssertTrue(
      store.current.tabs.elementsEqual([t[1], t[2], t[3], t[0]], by: ===), "[b, b, b, a]")
    XCTAssertTrue(activeTab(of: store) === t[0], "他の連の移動でも active は同じタブ")
  }

  func testMoveSegmentToEndIsABoundary() {
    let store = makeStore(["a", "a", "b"])
    let t = store.current.tabs

    XCTAssertTrue(store.moveSegment(containing: 0, to: 3))
    XCTAssertTrue(store.current.tabs.elementsEqual([t[2], t[0], t[1]], by: ===), "[b, a, a]")
  }

  func testMoveSegmentStaysOnItsOwnSide() {
    let store = makeStore(["b", "a", "job:a", "job:c"])

    for (from, to) in [(0, 3), (0, 4), (1, 3), (2, 1), (3, 0), (3, 1)] {
      XCTAssertFalse(store.moveSegment(containing: from, to: to), "\(from) → \(to)")
    }
    XCTAssertTrue(store.moveSegment(containing: 0, to: 2))
    XCTAssertTrue(store.moveSegment(containing: 3, to: 2))
    XCTAssertEqual(keys(store.current), ["a", "b", "job:c", "job:a"])

    let leftAdjacent = makeStore(["b", "a", "job:a", "job:c"])
    XCTAssertTrue(leftAdjacent.moveSegment(containing: 1, to: 0))
    XCTAssertEqual(keys(leftAdjacent.current), ["a", "b", "job:a", "job:c"])

    let rightAdjacent = makeStore(["b", "a", "job:a", "job:c"])
    XCTAssertTrue(rightAdjacent.moveSegment(containing: 2, to: 4))
    XCTAssertEqual(keys(rightAdjacent.current), ["b", "a", "job:c", "job:a"])
  }

  func testMoveSegmentRejectsNonBoundaryDestination() {
    let store = makeStore(["a", "b", "b", "c"])
    let before = store.current.tabs

    XCTAssertFalse(store.moveSegment(containing: 0, to: 2), "b の連の中")
    XCTAssertTrue(store.current.tabs.elementsEqual(before, by: ===), "配列は不変")
  }

  func testMoveSegmentToOwnBoundariesIsNoOp() {
    let store = makeStore(["a", "b", "b", "c"])
    let before = store.current.tabs

    XCTAssertFalse(store.moveSegment(containing: 1, to: 1), "自連の lowerBound")
    XCTAssertFalse(store.moveSegment(containing: 1, to: 3), "自連の upperBound")
    XCTAssertTrue(store.current.tabs.elementsEqual(before, by: ===), "配列は不変")
  }

  func testMoveSegmentRejectsOutOfRange() {
    let store = makeStore(["a", "b"])
    let before = store.current.tabs

    XCTAssertFalse(store.moveSegment(containing: 2, to: 0), "from が範囲外")
    XCTAssertFalse(store.moveSegment(containing: 0, to: 3), "to > count")
    XCTAssertTrue(store.current.tabs.elementsEqual(before, by: ===), "配列は不変")
  }
}
