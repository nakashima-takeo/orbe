import OrbeTestSupport
import XCTest

@testable import Orbe

/// 会話の Stash の一覧（`HarnessStash`）が保存先と画面へ渡す内容を守る。
///
/// 壊れると何が起きるか: 書き換えた Stash が再起動で元の文に戻る、送った Stash が再起動後に現れる、新しい Stash が
/// 一覧の途中に入る、空の Stash が残る。
@MainActor
final class HarnessStashTests: OrbeTestCase {
  /// 新しい項目は原文のまま先頭に入り、空白だけの本文は加えも書き換えもしない。追加・書き換え・取り除きのたびに、
  /// 最新の一覧を渡す。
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
