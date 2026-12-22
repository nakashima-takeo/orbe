import OrbeTestSupport
import XCTest

@testable import Orbe

/// 会話の Stash の一覧（`HarnessStash`）の並び・番号・空白の扱いを守る。
///
/// 壊れると何が起きるか: 新しい Stash が一覧の途中に入る、空の Stash が残る、変更が保存されない。
@MainActor
final class HarnessStashTests: OrbeTestCase {
  /// 新しい項目は一覧の最大値の次の番号で先頭に入り、空白だけの本文は加わらない。変更のたびに最新の一覧を渡す。
  func testAddUpdateRemoveKeepOrderAndNotifyLatestItems() {
    let stash = HarnessStash()
    var notified: [[HarnessStashItem]] = []
    stash.onChange = { notified.append($0) }

    stash.load([HarnessStashItem(seq: 4, text: "四"), HarnessStashItem(seq: 2, text: "二")])
    XCTAssertEqual(notified, [], "読込は変更として伝えない")
    XCTAssertEqual(stash.add(" 五 \n")?.seq, 5)
    XCTAssertNil(stash.add(" \n\t"))
    XCTAssertEqual(stash.items.map(\.text), [" 五 \n", "四", "二"], "原文のまま持つ")

    stash.update(seq: 4, text: "四の改稿")
    stash.update(seq: 4, text: "  ")
    XCTAssertEqual(stash.item(seq: 4)?.text, "四の改稿")
    stash.remove(seq: 5)
    stash.remove(seq: 5)
    XCTAssertEqual(stash.items.map(\.seq), [4, 2])
    XCTAssertEqual(notified.count, 3, "変わらない操作は伝えない")
    XCTAssertEqual(notified.last, stash.items)
  }

  /// DB の非空制約に反する U+0000 は本文から除く。
  func testNulCharactersAreRemoved() {
    let stash = HarnessStash()
    XCTAssertEqual(stash.add("\0本文\0")?.text, "本文")
    XCTAssertNil(stash.add("\0 \0"))
  }
}
