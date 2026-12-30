import XCTest

@testable import Orbe

extension SessionStoreTabGroupTests {

  func testClosingRightEndOfSegmentFocusesLeftNeighborInSameSegment() {
    for arrangement in [["a", "a", "b"], ["a", "a", "job:a"]] {
      let store = makeStore(arrangement, active: 1)
      let left = store.current.tabs[0]

      guard
        case .activeSelectionChanged = store.removeTab(activeTab(of: store), origin: .gesture)
      else { return XCTFail("選んでいたタブを閉じたので選択が替わる (\(arrangement))") }

      XCTAssertEqual(store.screen.selectedTabIndex(in: store.current), 0, "同じ連の左隣 (\(arrangement))")
      XCTAssertTrue(activeTab(of: store) === left, "\(arrangement)")
    }
  }

  func testClosingMiddleOfSegmentFocusesRightNeighbor() {
    let store = makeStore(["a", "a", "a", "b"], active: 1)
    let right = store.current.tabs[2]

    guard
      case .activeSelectionChanged = store.removeTab(activeTab(of: store), origin: .gesture)
    else { return XCTFail("選んでいたタブを閉じたので選択が替わる") }

    XCTAssertEqual(store.screen.selectedTabIndex(in: store.current), 1, "index 据え置き＝右隣")
    XCTAssertTrue(activeTab(of: store) === right)
  }

  func testClosingSingletonFocusesRightNeighborAcrossSegments() {
    for arrangement in [["a", "b", "c", "c"], ["a", "job:a", "job:b"]] {
      let store = makeStore(arrangement, active: 1)
      let right = store.current.tabs[2]

      guard
        case .activeSelectionChanged = store.removeTab(activeTab(of: store), origin: .gesture)
      else { return XCTFail("選んでいたタブを閉じたので選択が替わる (\(arrangement))") }

      XCTAssertEqual(store.screen.selectedTabIndex(in: store.current), 1, "\(arrangement)")
      XCTAssertTrue(activeTab(of: store) === right, "単独タブは連の規則を持たない (\(arrangement))")
    }
  }
}
