import OrbeTestSupport
import XCTest

@testable import Orbe

/// 最近使った値の覚え。壊れると、使い続けている値を作り直す（PR のコメントの絵を描き直すたびに字を組み、打鍵が重くなる）か、
/// 使わなくなった値を持ち続ける（見たコメントの数だけ、覚えが増え続ける）。
final class RecentMemoTests: OrbeTestCase {
  /// 鍵ごとに作った回数を数える覚え（上限 2）。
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

  /// 覚えた値は作り直さない。ほかの鍵を上限より多く覚えた後も、その間に使っていた値は作り直さない。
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

  /// 覚える数には上限がある——上限の 2 倍の数のほかの鍵を覚える間に使わなかった値は手放し、次に使うときに作り直す。
  func testAValueNotUsedForLongIsDropped() {
    var counted = Counted()
    _ = counted.value(1)
    for key in 2...5 { _ = counted.value(key) }
    XCTAssertEqual(counted.made[1], 1, "前提: 手放した値は、使うまで作らない")
    XCTAssertEqual(counted.value(1), 10)
    XCTAssertEqual(counted.made[1], 2, "使わなかった値は手放している")
  }
}
