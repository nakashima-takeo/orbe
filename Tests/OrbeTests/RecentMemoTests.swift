import OrbeTestSupport
import XCTest

@testable import Orbe

final class RecentMemoTests: OrbeTestCase {
  private struct Counted {
    var memo = RecentMemo<Int, Int>(limit: 2)
    var made: [Int: Int] = [:]

    mutating func value(_ key: Int) -> Int {
      memo.value(for: key) {
        made[key, default: 0] += 1
        return key * 10
      }
    }
  }

  func testAValueInUseIsNotMadeAgain() {
    var counted = Counted()
    XCTAssertEqual(counted.value(1), 10)
    XCTAssertEqual(counted.value(1), 10)
    for key in 2...9 {
      XCTAssertEqual(counted.value(key), key * 10)
      XCTAssertEqual(counted.value(1), 10)
    }
    XCTAssertEqual(counted.made[1], 1, "使い続けている値は作り直さない")
    XCTAssertEqual(counted.made.values.max(), 1)
  }

  func testAValueNotUsedForLongIsDropped() {
    var counted = Counted()
    _ = counted.value(1)
    for key in 2...5 { _ = counted.value(key) }
    XCTAssertEqual(counted.made[1], 1, "前提: 手放した値は、使うまで作らない")
    XCTAssertEqual(counted.value(1), 10)
    XCTAssertEqual(counted.made[1], 2, "使わなかった値は手放している")
  }
}
