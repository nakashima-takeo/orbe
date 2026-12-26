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

  func testExhaustedSequenceRejectsAdditionWithoutChangingItems() {
    let stash = HarnessStash()
    stash.load([HarnessStashItem(seq: Int.max - 1, text: "既存")])
    XCTAssertEqual(stash.add("最後")?.seq, Int.max)
    let saved = stash.items
    stash.load(saved)
    stash.onChange = { _ in XCTFail("追加できない場合は保存しない") }
    XCTAssertNil(stash.add("追加"))
    XCTAssertEqual(stash.items, saved)
  }

  func testAddAndUpdateStripNULBytesEvenWithCombiningMarks() throws {
    let stash = HarnessStash()
    let added = try XCTUnwrap(stash.add("a\0\u{0301}b\0\u{0308}c"))
    XCTAssertFalse(added.text.utf8.contains(0x00), "add で結合文字付き NUL を残さない")
    XCTAssertEqual(Data(added.text.utf8), Data("a\u{0301}b\u{0308}c".utf8))

    stash.update(seq: added.seq, text: "x\0\u{FE0F}y\0\u{0301}z")
    let updated = try XCTUnwrap(stash.item(seq: added.seq))
    XCTAssertFalse(updated.text.utf8.contains(0x00), "update で結合文字付き NUL を残さない")
    XCTAssertEqual(Data(updated.text.utf8), Data("x\u{FE0F}y\u{0301}z".utf8))

    XCTAssertNil(stash.add("\0 \n\t"), "NUL 除去後に空白のみになる入力は保存しない")
  }
}
