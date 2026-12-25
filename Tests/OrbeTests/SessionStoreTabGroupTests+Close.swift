import XCTest

@testable import Orbe

extension SessionStoreTabGroupTests {

  func testClosingRightEndOfSegmentFocusesLeftNeighborInSameSegment() {
    let store = makeStore(["a", "a", "b"], active: 1)
    let left = store.current.tabs[0]

    guard
      case .activeSelectionChanged = store.removeTab(activeTab(store.current), origin: .gesture)
    else { return XCTFail("選んでいたタブを閉じたので選択が替わる") }

    XCTAssertEqual(store.current.selectedTabIndex, 0, "同じ連の左隣")
    XCTAssertTrue(activeTab(store.current) === left)
  }

  func testClosingMiddleOfSegmentFocusesRightNeighbor() {
    let store = makeStore(["a", "a", "a", "b"], active: 1)
    let right = store.current.tabs[2]

    guard
      case .activeSelectionChanged = store.removeTab(activeTab(store.current), origin: .gesture)
    else { return XCTFail("選んでいたタブを閉じたので選択が替わる") }

    XCTAssertEqual(store.current.selectedTabIndex, 1, "index 据え置き＝右隣")
    XCTAssertTrue(activeTab(store.current) === right)
  }

  func testClosingSingletonFocusesRightNeighborAcrossSegments() {
    let store = makeStore(["a", "b", "c", "c"], active: 1)
    let right = store.current.tabs[2]

    guard
      case .activeSelectionChanged = store.removeTab(activeTab(store.current), origin: .gesture)
    else { return XCTFail("選んでいたタブを閉じたので選択が替わる") }

    XCTAssertEqual(store.current.selectedTabIndex, 1)
    XCTAssertTrue(activeTab(store.current) === right, "単独タブは連の規則を持たない")
  }
}
