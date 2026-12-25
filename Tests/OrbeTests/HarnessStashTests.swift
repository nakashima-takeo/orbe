import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class HarnessStashTests: OrbeTestCase {
  func testEveryChangeHandsOverLatestItemsNewestFirst() {
    let stash = HarnessStash()
    var handed: [HarnessStashItem] = []
    stash.onChange = { handed = $0 }
    stash.load([HarnessStashItem(seq: 4, text: "四"), HarnessStashItem(seq: 2, text: "二")])

    let added = stash.add(" 五 \n")
    XCTAssertNil(stash.add(" \n\t"))
    XCTAssertEqual(handed.map(\.text), [" 五 \n", "四", "二"])

    stash.update(seq: 4, text: "四の改稿")
    stash.update(seq: 4, text: "  ")
    XCTAssertEqual(handed.map(\.text), [" 五 \n", "四の改稿", "二"])

    stash.remove(seq: added?.seq ?? 0)
    XCTAssertEqual(handed.map(\.text), ["四の改稿", "二"])
    XCTAssertEqual(stash.items, handed)
  }
}
